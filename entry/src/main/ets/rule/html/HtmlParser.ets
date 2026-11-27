/**
 * 迁移自 legado 依赖的 jsoup:
 *   org.jsoup.Jsoup.parse(html)                      → HtmlParser.parse
 *   org.jsoup.Jsoup.parse(html, Parser.xmlParser())  → HtmlParser.parseXml
 *   org.jsoup.parser.HtmlTreeBuilder / Tokeniser      → 本文件的单遍容错状态机
 *   org.jsoup.parser.Parser.unescapeEntities          → decodeHtmlEntities
 * 调用点：model/analyzeRule/AnalyzeByJSoup.kt 的 parse(doc) —— `<?xml` 开头走 xmlParser，
 * 其余一律走 HTML 解析器（所以这里必须有 parseAuto 这个等价入口）。
 *
 * 差异 / 取捨：
 *   · jsoup 是完整的 HTML5 树构建器（含插入模式、表单指针、foster parenting 等上千行状态机）。
 *     书源站点真正需要的是「畸形也能出树」，所以这里实现的是**容错子集**：
 *       - 不闭合标签：遇到父级结束标签时隐式关闭中间层；到 EOF 全部关闭
 *       - 自闭合：`<br/>`、`<img src=x />`、XML 模式下的 `<a/>`
 *       - 注释 `<!-- -->`（未收尾则吞到 EOF）、CDATA `<![CDATA[ ]]>`
 *       - 声明 `<!DOCTYPE ...>`、`<?xml ...?>`：原文保留，序列化原样写回
 *       - 属性：单引号 / 双引号 / 无引号 / 空值布尔属性；属性值里的 `>` 不再当标签结束
 *       - 未转义实体（含无分号的旧写法）与数字实体；查询串 `a=1&b=2` 不会被误吞
 *       - raw text：<script>/<style> 内容原样保留（不解实体、不解析标签）
 *       - RCDATA：<title>/<textarea> 内容不解析标签但解实体
 *       - 隐式闭合：<li> <p> <td> <th> <tr> <option> <dt> <dd>，以及块级元素关闭打开的 <p>
 *     **不做**：表格 foster parenting、<html>/<head>/<body> 的严格插入模式切换、
 *     <select> 内的非法子元素纠正 —— 书源选择器不依赖这些。
 *   · jsoup 总是产出 <html><head><body> 骨架（书源选择器里 `body`、`head` 会真的出现），
 *     这里保留该行为：parse() 建骨架，parseFragment()/parseXml() 不建。
 *   · 相邻文本节点合并成一个 TEXT 节点（减少节点数，text()/ownText() 结果不变）。
 *   · 全部字符串处理，不用任何 ohos API：可在 worker / 纯逻辑测试里直接跑。
 */

import { HtmlNode, HtmlNodeType, HTML_RAW_TEXT_TAGS, HTML_RCDATA_TAGS, HTML_VOID_TAGS, isHtmlSpaceCode, trimHtmlSpace } from './HtmlNode';

/** 名称实体表：HTML 里书源站会出现的常见命名实体（大小写按 HTML 规范各自登记） */
const HTML_NAMED_ENTITIES: Map<string, string> = new Map<string, string>([
  ['amp', '&'], ['AMP', '&'], ['lt', '<'], ['LT', '<'], ['gt', '>'], ['GT', '>'],
  ['quot', '"'], ['QUOT', '"'], ['apos', '\''], ['nbsp', '\u00a0'], ['NBSP', '\u00a0'],
  ['copy', '\u00a9'], ['reg', '\u00ae'], ['trade', '\u2122'], ['hellip', '\u2026'],
  ['mdash', '\u2014'], ['ndash', '\u2013'], ['lsquo', '\u2018'], ['rsquo', '\u2019'],
  ['ldquo', '\u201c'], ['rdquo', '\u201d'], ['sbquo', '\u201a'], ['bdquo', '\u201e'],
  ['laquo', '\u00ab'], ['raquo', '\u00bb'], ['lsaquo', '\u2039'], ['rsaquo', '\u203a'],
  ['middot', '\u00b7'], ['bull', '\u2022'], ['times', '\u00d7'], ['divide', '\u00f7'],
  ['deg', '\u00b0'], ['plusmn', '\u00b1'], ['frac12', '\u00bd'], ['frac14', '\u00bc'],
  ['frac34', '\u00be'], ['sup1', '\u00b9'], ['sup2', '\u00b2'], ['sup3', '\u00b3'],
  ['micro', '\u00b5'], ['para', '\u00b6'], ['sect', '\u00a7'], ['prime', '\u2032'],
  ['Prime', '\u2033'], ['euro', '\u20ac'], ['pound', '\u00a3'], ['yen', '\u00a5'],
  ['cent', '\u00a2'], ['curren', '\u00a4'], ['larr', '\u2190'], ['uarr', '\u2191'],
  ['rarr', '\u2192'], ['darr', '\u2193'], ['harr', '\u2194'], ['rArr', '\u21d2'],
  ['lArr', '\u21d0'], ['hArr', '\u21d4'], ['spades', '\u2660'], ['clubs', '\u2663'],
  ['hearts', '\u2665'], ['diams', '\u2666'], ['loz', '\u25ca'], ['ensp', '\u2002'],
  ['emsp', '\u2003'], ['thinsp', '\u2009'], ['zwnj', '\u200c'], ['zwj', '\u200d'],
  ['shy', '\u00ad'], ['iexcl', '\u00a1'], ['iquest', '\u00bf'], ['acute', '\u00b4'],
  ['uml', '\u00a8'], ['macr', '\u00af'], ['cedil', '\u00b8'], ['ordf', '\u00aa'],
  ['ordm', '\u00ba'], ['not', '\u00ac'], ['brvbar', '\u00a6'], ['dagger', '\u2020'],
  ['Dagger', '\u2021'], ['permil', '\u2030'], ['oline', '\u203e'], ['frasl', '\u2044'],
  ['Agrave', '\u00c0'], ['Aacute', '\u00c1'], ['Acirc', '\u00c2'], ['Atilde', '\u00c3'],
  ['Auml', '\u00c4'], ['Aring', '\u00c5'], ['AElig', '\u00c6'], ['Ccedil', '\u00c7'],
  ['Egrave', '\u00c8'], ['Eacute', '\u00c9'], ['Ecirc', '\u00ca'], ['Euml', '\u00cb'],
  ['Igrave', '\u00cc'], ['Iacute', '\u00cd'], ['Icirc', '\u00ce'], ['Iuml', '\u00cf'],
  ['Ntilde', '\u00d1'], ['Ograve', '\u00d2'], ['Oacute', '\u00d3'], ['Ocirc', '\u00d4'],
  ['Otilde', '\u00d5'], ['Ouml', '\u00d6'], ['Oslash', '\u00d8'], ['Ugrave', '\u00d9'],
  ['Uacute', '\u00da'], ['Ucirc', '\u00db'], ['Uuml', '\u00dc'], ['Yacute', '\u00dd'],
  ['szlig', '\u00df'], ['agrave', '\u00e0'], ['aacute', '\u00e1'], ['acirc', '\u00e2'],
  ['atilde', '\u00e3'], ['auml', '\u00e4'], ['aring', '\u00e5'], ['aelig', '\u00e6'],
  ['ccedil', '\u00e7'], ['egrave', '\u00e8'], ['eacute', '\u00e9'], ['ecirc', '\u00ea'],
  ['euml', '\u00eb'], ['igrave', '\u00ec'], ['iacute', '\u00ed'], ['icirc', '\u00ee'],
  ['iuml', '\u00ef'], ['ntilde', '\u00f1'], ['ograve', '\u00f2'], ['oacute', '\u00f3'],
  ['ocirc', '\u00f4'], ['otilde', '\u00f5'], ['ouml', '\u00f6'], ['oslash', '\u00f8'],
  ['ugrave', '\u00f9'], ['uacute', '\u00fa'], ['ucirc', '\u00fb'], ['uuml', '\u00fc'],
  ['yacute', '\u00fd'], ['yuml', '\u00ff'], ['alpha', '\u03b1'], ['beta', '\u03b2'],
  ['gamma', '\u03b3'], ['delta', '\u03b4'], ['epsilon', '\u03b5'], ['lambda', '\u03bb'],
  ['mu', '\u03bc'], ['pi', '\u03c0'], ['sigma', '\u03c3'], ['omega', '\u03c9'],
  ['Omega', '\u03a9'], ['Delta', '\u0394'], ['Sigma', '\u03a3'], ['radic', '\u221a'],
  ['infin', '\u221e'], ['ne', '\u2260'], ['le', '\u2264'], ['ge', '\u2265'],
  ['asymp', '\u2248'], ['equiv', '\u2261'], ['sum', '\u2211'], ['prod', '\u220f'],
  ['int', '\u222b'], ['there4', '\u2234'], ['sim', '\u223c'], ['ang', '\u2220'],
  ['perp', '\u22a5'], ['sdot', '\u22c5'], ['minus', '\u2212'], ['lowast', '\u2217'],
  ['star', '\u2606'], ['starf', '\u2605'], ['check', '\u2713'], ['cross', '\u2717'],
  ['sol', '/'], ['bsol', '\\'], ['lpar', '('], ['rpar', ')'], ['lsqb', '['],
  ['rsqb', ']'], ['lbrack', '['], ['rbrack', ']'], ['lcub', '{'], ['rcub', '}'],
  ['lbrace', '{'], ['rbrace', '}'], ['colon', ':'], ['semi', ';'], ['comma', ','],
  ['period', '.'], ['excl', '!'], ['quest', '?'], ['num', '#'], ['percnt', '%'],
  ['dollar', '$'], ['ast', '*'], ['plus', '+'], ['equals', '='], ['commat', '@'],
  ['Hat', '^'], ['grave', '`'], ['verbar', '|'], ['vert', '|'], ['tilde', '\u02dc'],
  ['dArr', '\u21d3'], ['uArr', '\u21d1'], ['lArr2', '\u21d0']
]);

/** 实体的值 + 消费到的下标（含分号） */
interface EntityMatch {
  value: string;
  end: number;
}

/** 已读出的开始标签 */
interface HtmlStartTag {
  name: string;
  attrs: Map<string, string>;
  selfClosing: boolean;
}

/** `<head>` 里允许出现的标签：出现这些不切换到 body（对齐 jsoup 的 head 插入模式粗粒度版） */
const HTML_HEAD_TAGS: Set<string> = new Set<string>([
  'meta', 'link', 'base', 'basefont', 'bgsound', 'title', 'style', 'script', 'noscript',
  'template', 'noframes'
]);

/** 这些标签出现时会隐式关闭仍在打开的 <p>（含表格单元：HTML5 里表格标签不该嵌在 p 内） */
const HTML_CLOSES_P_TAGS: Set<string> = new Set<string>([
  'div', 'p', 'ul', 'ol', 'dl', 'blockquote', 'pre', 'table', 'h1', 'h2', 'h3', 'h4', 'h5',
  'h6', 'section', 'article', 'header', 'footer', 'nav', 'aside', 'form', 'fieldset',
  'address', 'hr', 'figure', 'main', 'details', 'menu', 'dir', 'center', 'listing', 'xmp',
  'td', 'th', 'tr', 'tbody', 'thead', 'tfoot', 'caption', 'colgroup'
]);

/** 标签名首字符：字母、下划线、冒号（XML 命名空间） */
function isTagNameStart(ch: string): boolean {
  if (ch.length === 0) {
    return false;
  }
  const code: number = ch.charCodeAt(0);
  return (code >= 65 && code <= 90) || (code >= 97 && code <= 122) || code === 95 || code === 58;
}

/** 标签名后续字符 */
function isTagNameChar(ch: string): boolean {
  if (ch.length === 0) {
    return false;
  }
  const code: number = ch.charCodeAt(0);
  if ((code >= 65 && code <= 90) || (code >= 97 && code <= 122)) {
    return true;
  }
  if (code >= 48 && code <= 57) {
    return true;
  }
  return code === 45 || code === 95 || code === 58 || code === 46;
}

function isAsciiAlnum(ch: string): boolean {
  if (ch.length === 0) {
    return false;
  }
  const code: number = ch.charCodeAt(0);
  return (code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
}

/**
 * 解 HTML 实体（含无分号的旧写法与数字实体）。
 * 与 utils/StringUtils.decodeHtmlEntities 的差别：那个是给「整段纯文本」用的正则版，
 * 这里按字符流逐段扫描，性能与容错都更适合解析器热路径；两者语义一致的部分不重复实现。
 */
export function decodeHtmlEntities(input: string): string {
  if (input.length === 0 || input.indexOf('&') < 0) {
    return input;
  }
  let out: string = '';
  let i: number = 0;
  const len: number = input.length;
  while (i < len) {
    const ch: string = input.charAt(i);
    if (ch !== '&') {
      out += ch;
      i++;
      continue;
    }
    const match: EntityMatch | null = matchEntityAt(input, i);
    if (match === null) {
      out += '&';
      i++;
      continue;
    }
    out += match.value;
    i = match.end;
  }
  return out;
}

/** 从 `&` 处尝试匹配一个实体；失败返回 null（调用方写回字面 &） */
function matchEntityAt(s: string, ampIndex: number): EntityMatch | null {
  const len: number = s.length;
  let i: number = ampIndex + 1;
  if (i >= len) {
    return null;
  }
  if (s.charAt(i) === '#') {
    i++;
    let hex: boolean = false;
    if (i < len && (s.charAt(i) === 'x' || s.charAt(i) === 'X')) {
      hex = true;
      i++;
    }
    const digitsStart: number = i;
    while (i < len) {
      const ch: string = s.charAt(i);
      const code: number = ch.charCodeAt(0);
      const ok: boolean = hex
        ? ((code >= 48 && code <= 57) || (code >= 65 && code <= 70) || (code >= 97 && code <= 102))
        : (code >= 48 && code <= 57);
      if (!ok) {
        break;
      }
      i++;
    }
    if (i === digitsStart) {
      return null;
    }
    const code: number = hex
      ? Number.parseInt(s.substring(digitsStart, i), 16)
      : Number.parseInt(s.substring(digitsStart, i), 10);
    if (Number.isNaN(code) || code <= 0 || code > 0x10FFFF) {
      return null;
    }
    let end: number = i;
    if (end < len && s.charAt(end) === ';') {
      end++;
    }
    const match: EntityMatch = { value: String.fromCodePoint(code), end: end };
    return match;
  }
  const nameStart: number = i;
  while (i < len && isAsciiAlnum(s.charAt(i))) {
    i++;
  }
  if (i === nameStart) {
    return null;
  }
  const name: string = s.substring(nameStart, i);
  const hasSemicolon: boolean = i < len && s.charAt(i) === ';';
  if (hasSemicolon) {
    const exact: string | undefined = HTML_NAMED_ENTITIES.get(name);
    if (exact !== undefined) {
      const match: EntityMatch = { value: exact, end: i + 1 };
      return match;
    }
  }
  // 无分号旧写法 / 名字里混进了后续字符：按最长可识别前缀兜底，但下一个字符不能是
  // 字母数字或 '='（避免把 URL 查询串 ?a=1&sect=2 里的 &sect 当实体吞掉）
  const maxPrefix: number = hasSemicolon ? name.length - 1 : name.length;
  for (let size = maxPrefix; size >= 2; size--) {
    const hit: string | undefined = HTML_NAMED_ENTITIES.get(name.substring(0, size));
    if (hit === undefined) {
      continue;
    }
    const after: number = nameStart + size;
    const next: string = after < len ? s.charAt(after) : '';
    if (next === ';') {
      const match: EntityMatch = { value: hit, end: after + 1 };
      return match;
    }
    if (next.length > 0 && !isAsciiAlnum(next) && next !== '=') {
      const match: EntityMatch = { value: hit, end: after };
      return match;
    }
  }
  return null;
}

/** 大小写不敏感地找子串（用于定位 `</script>` 这类结束标签） */
function indexOfIgnoreCase(haystack: string, needle: string, from: number): number {
  const needleLen: number = needle.length;
  if (needleLen === 0 || haystack.length < needleLen) {
    return -1;
  }
  const last: number = haystack.length - needleLen;
  const first: string = needle.charAt(0).toLowerCase();
  for (let i = from < 0 ? 0 : from; i <= last; i++) {
    if (haystack.charAt(i).toLowerCase() !== first) {
      continue;
    }
    let hit: boolean = true;
    for (let j = 1; j < needleLen; j++) {
      if (haystack.charAt(i + j).toLowerCase() !== needle.charAt(j).toLowerCase()) {
        hit = false;
        break;
      }
    }
    if (hit) {
      return i;
    }
  }
  return -1;
}

/**
 * 树构建器：单遍扫描，边读边建树。
 * 结构：doc(html(head, body)) / 或 doc(fragment 子节点) / 或 doc(XML 声明与根元素)
 */
class HtmlTreeBuilder {
  private html: string;
  private length: number;
  private pos: number = 0;
  private baseUri: string;
  private xmlMode: boolean;
  private wrapDocument: boolean;

  private doc: HtmlNode;
  private htmlEl: HtmlNode | null = null;
  private headEl: HtmlNode | null = null;
  private bodyEl: HtmlNode | null = null;
  /** 尚未进入 body 时收 head 内容 */
  private inHead: boolean = false;
  /** 当前打开的元素栈（不含固定骨架） */
  private stack: HtmlNode[] = [];
  /** 栈为空时新节点的落点 */
  private base: HtmlNode;

  constructor(html: string, baseUri: string, xmlMode: boolean, wrapDocument: boolean) {
    this.html = html;
    this.length = html.length;
    this.baseUri = baseUri;
    this.xmlMode = xmlMode;
    this.wrapDocument = wrapDocument;
    this.doc = HtmlNode.createDocument();
    this.doc.baseUri = baseUri;
    if (wrapDocument && !xmlMode) {
      const htmlEl: HtmlNode = HtmlNode.createElement('html');
      const headEl: HtmlNode = HtmlNode.createElement('head');
      const bodyEl: HtmlNode = HtmlNode.createElement('body');
      this.doc.appendChild(htmlEl);
      htmlEl.appendChild(headEl);
      htmlEl.appendChild(bodyEl);
      this.htmlEl = htmlEl;
      this.headEl = headEl;
      this.bodyEl = bodyEl;
      this.base = headEl;
      this.inHead = true;
    } else {
      this.base = this.doc;
      this.inHead = false;
    }
  }

  // ────────────────────────── 主循环 ──────────────────────────

  /** 建树并返回文档根（不叫 build：ArkTS 的检查链会把名为 build 的方法体当 ArkUI UI 树处理） */
  run(): HtmlNode {
    while (this.pos < this.length) {
      const lt: number = this.html.indexOf('<', this.pos);
      if (lt < 0) {
        this.appendText(this.html.substring(this.pos));
        this.pos = this.length;
        break;
      }
      if (lt > this.pos) {
        this.appendText(this.html.substring(this.pos, lt));
        this.pos = lt;
      }
      this.consumeMarkup();
    }
    // EOF：未闭合的元素直接视为已闭合
    this.stack = [];
    return this.doc;
  }

  private current(): HtmlNode {
    return this.stack.length > 0 ? this.stack[this.stack.length - 1] : this.base;
  }

  /** 处理 pos 处的 '<'，保证 pos 前进（除非已到末尾） */
  private consumeMarkup(): void {
    const s: string = this.html;
    const start: number = this.pos;
    if (s.startsWith('<!--', start)) {
      this.readComment(start);
      return;
    }
    if (s.startsWith('<![CDATA[', start)) {
      this.readCdata(start);
      return;
    }
    if (s.startsWith('<!', start) || s.startsWith('<?', start)) {
      this.readDeclaration(start);
      return;
    }
    if (s.startsWith('</', start)) {
      this.readEndTag(start);
      return;
    }
    if (isTagNameStart(s.charAt(start + 1))) {
      this.readStartTag(start);
      return;
    }
    // 孤立的 '<'：当文本
    this.appendText('<');
    this.pos = start + 1;
  }

  // ────────────────────────── 各类词法单元 ──────────────────────────

  private readComment(start: number): void {
    const end: number = this.html.indexOf('-->', start + 4);
    if (end < 0) {
      this.appendNode(HtmlNode.createComment(this.html.substring(start + 4)));
      this.pos = this.length;
      return;
    }
    this.appendNode(HtmlNode.createComment(this.html.substring(start + 4, end)));
    this.pos = end + 3;
  }

  private readCdata(start: number): void {
    const end: number = this.html.indexOf(']]>', start + 9);
    if (end < 0) {
      this.appendNode(HtmlNode.createCdata(this.html.substring(start + 9)));
      this.pos = this.length;
      return;
    }
    this.appendNode(HtmlNode.createCdata(this.html.substring(start + 9, end)));
    this.pos = end + 3;
  }

  /** <!DOCTYPE ...> / <?xml ...?> / 其它处理指令：原文整体保留 */
  private readDeclaration(start: number): void {
    const isProcessingInstruction: boolean = this.html.startsWith('<?', start);
    const terminator: string = isProcessingInstruction ? '?>' : '>';
    let end: number = this.html.indexOf(terminator, start + 2);
    let next: number;
    if (end < 0) {
      // 容忍 `<?xml ...>` 少写问号
      end = this.html.indexOf('>', start + 2);
      next = end < 0 ? this.length : end + 1;
    } else {
      next = end + terminator.length;
    }
    const rawEnd: number = end < 0 ? this.length : next;
    this.doc.appendChild(HtmlNode.createDeclaration(this.html.substring(start, rawEnd)));
    this.pos = next;
  }

  private readEndTag(start: number): void {
    const s: string = this.html;
    let i: number = start + 2;
    const nameStart: number = i;
    while (i < this.length && isTagNameChar(s.charAt(i))) {
      i++;
    }
    const rawName: string = s.substring(nameStart, i);
    while (i < this.length && s.charAt(i) !== '>') {
      i++;
    }
    this.pos = i < this.length ? i + 1 : this.length;
    if (rawName.length === 0) {
      return;
    }
    this.handleEndTag(this.xmlMode ? rawName : rawName.toLowerCase());
  }

  private readStartTag(start: number): void {
    const s: string = this.html;
    let i: number = start + 1;
    const nameStart: number = i;
    while (i < this.length && isTagNameChar(s.charAt(i))) {
      i++;
    }
    const rawName: string = s.substring(nameStart, i);
    const attrs: Map<string, string> = new Map<string, string>();
    let selfClosing: boolean = false;
    while (i < this.length) {
      while (i < this.length && isHtmlSpaceCode(s.charCodeAt(i))) {
        i++;
      }
      if (i >= this.length) {
        break;
      }
      const ch: string = s.charAt(i);
      if (ch === '>') {
        i++;
        break;
      }
      if (ch === '/') {
        if (s.charAt(i + 1) === '>') {
          selfClosing = true;
          i += 2;
          break;
        }
        i++;
        continue;
      }
      // 属性名
      const attrStart: number = i;
      while (i < this.length) {
        const c: string = s.charAt(i);
        if (c === '=' || c === '>' || c === '/' || isHtmlSpaceCode(s.charCodeAt(i))) {
          break;
        }
        i++;
      }
      const rawAttrName: string = s.substring(attrStart, i);
      if (rawAttrName.length === 0) {
        i++;
        continue;
      }
      // 可选 =value
      let probe: number = i;
      while (probe < this.length && isHtmlSpaceCode(s.charCodeAt(probe))) {
        probe++;
      }
      let value: string = '';
      if (probe < this.length && s.charAt(probe) === '=') {
        i = probe + 1;
        while (i < this.length && isHtmlSpaceCode(s.charCodeAt(i))) {
          i++;
        }
        if (i < this.length) {
          const quote: string = s.charAt(i);
          if (quote === '"' || quote === '\'') {
            i++;
            const valueStart: number = i;
            while (i < this.length && s.charAt(i) !== quote) {
              i++;
            }
            value = s.substring(valueStart, i);
            if (i < this.length) {
              i++;
            }
          } else {
            const valueStart: number = i;
            while (i < this.length) {
              const c: string = s.charAt(i);
              if (isHtmlSpaceCode(s.charCodeAt(i)) || c === '>') {
                break;
              }
              i++;
            }
            value = s.substring(valueStart, i);
          }
        }
      }
      const attrName: string = this.xmlMode ? rawAttrName : rawAttrName.toLowerCase();
      if (!attrs.has(attrName)) {
        attrs.set(attrName, decodeHtmlEntities(value));
      }
    }
    this.pos = i;
    if (rawName.length === 0) {
      return;
    }
    const tag: HtmlStartTag = {
      name: this.xmlMode ? rawName : rawName.toLowerCase(),
      attrs: attrs,
      selfClosing: selfClosing
    };
    this.handleStartTag(tag);
  }

  // ────────────────────────── 树操作 ──────────────────────────

  private appendNode(node: HtmlNode): void {
    const target: HtmlNode = this.current();
    if (node.type === HtmlNodeType.TEXT) {
      const size: number = target.childNodeSize();
      if (size > 0) {
        const last: HtmlNode = target.childList[size - 1];
        if (last.type === HtmlNodeType.TEXT) {
          last.content += node.content;
          return;
        }
      }
    }
    target.appendChild(node);
  }

  private appendText(raw: string): void {
    if (raw.length === 0) {
      return;
    }
    if (this.inHead) {
      if (trimHtmlSpace(raw).length === 0) {
        return;
      }
      this.enterBody();
    }
    this.appendNode(HtmlNode.createText(decodeHtmlEntities(raw)));
  }

  private enterBody(): void {
    this.inHead = false;
    this.stack = [];
    if (this.bodyEl !== null) {
      this.base = this.bodyEl;
    }
  }

  private mergeAttrs(target: HtmlNode | null, attrs: Map<string, string>): void {
    if (target === null) {
      return;
    }
    attrs.forEach((value: string, key: string) => {
      if (!target.hasAttr(key)) {
        target.setAttr(key, value);
      }
    });
  }

  private handleStartTag(tag: HtmlStartTag): void {
    const name: string = tag.name;
    if (!this.xmlMode && this.wrapDocument) {
      if (name === 'html') {
        this.mergeAttrs(this.htmlEl, tag.attrs);
        return;
      }
      if (name === 'head') {
        this.mergeAttrs(this.headEl, tag.attrs);
        this.inHead = true;
        this.stack = [];
        if (this.headEl !== null) {
          this.base = this.headEl;
        }
        return;
      }
      if (name === 'body') {
        this.mergeAttrs(this.bodyEl, tag.attrs);
        this.enterBody();
        return;
      }
      if (this.inHead && !HTML_HEAD_TAGS.has(name)) {
        this.enterBody();
      }
    }
    if (!this.xmlMode) {
      this.applyImpliedEndTags(name);
    }
    const element: HtmlNode = HtmlNode.createElement(name, tag.attrs);
    this.appendNode(element);
    if (!this.xmlMode && HTML_VOID_TAGS.has(name)) {
      return;
    }
    if (tag.selfClosing) {
      return;
    }
    if (HTML_RAW_TEXT_TAGS.has(name)) {
      this.readRawContent(element, true);
      return;
    }
    if (!this.xmlMode && HTML_RCDATA_TAGS.has(name)) {
      this.readRawContent(element, false);
      return;
    }
    this.stack.push(element);
  }

  /**
   * 原始文本 / RCDATA 元素的内容：一直读到对应的结束标签。
   * raw=true 时内容不做实体解码（<script>/<style>），false 时解实体（<title>/<textarea>）。
   */
  private readRawContent(element: HtmlNode, raw: boolean): void {
    const closeTag: string = '</' + element.tagName;
    const idx: number = indexOfIgnoreCase(this.html, closeTag, this.pos);
    if (idx < 0) {
      const rest: string = this.html.substring(this.pos);
      this.pos = this.length;
      if (rest.length > 0) {
        element.appendChild(raw ? HtmlNode.createData(rest) : HtmlNode.createText(decodeHtmlEntities(rest)));
      }
      return;
    }
    const content: string = this.html.substring(this.pos, idx);
    if (content.length > 0) {
      element.appendChild(raw ? HtmlNode.createData(content) : HtmlNode.createText(decodeHtmlEntities(content)));
    }
    let i: number = idx + closeTag.length;
    while (i < this.length && this.html.charAt(i) !== '>') {
      i++;
    }
    this.pos = i < this.length ? i + 1 : this.length;
  }

  private handleEndTag(name: string): void {
    if (!this.xmlMode && this.wrapDocument) {
      if (name === 'head') {
        this.enterBody();
        return;
      }
      if (name === 'body' || name === 'html') {
        this.stack = [];
        if (this.bodyEl !== null) {
          this.base = this.bodyEl;
        }
        this.inHead = false;
        return;
      }
    }
    for (let i = this.stack.length - 1; i >= 0; i--) {
      if (this.stack[i].tagName === name) {
        // 中间未闭合的元素一并隐式关闭
        this.stack.splice(i, this.stack.length - i);
        return;
      }
    }
    // 没有对应开始标签的结束标签：忽略（书源站点的 HTML 常见）
  }

  /** 隐式结束标签：<li>/<p>/<td>/<tr> 等未闭合时按 HTML 的自动闭合规则处理 */
  private applyImpliedEndTags(name: string): void {
    if (this.stack.length === 0) {
      return;
    }
    const top: string = this.stack[this.stack.length - 1].tagName;
    if (name === 'li' && top === 'li') {
      this.stack.pop();
      return;
    }
    if ((name === 'dt' || name === 'dd') && (top === 'dt' || top === 'dd')) {
      this.stack.pop();
      return;
    }
    if (name === 'option' && top === 'option') {
      this.stack.pop();
      return;
    }
    if (name === 'optgroup' && top === 'option') {
      this.stack.pop();
      if (this.stack.length > 0 && this.stack[this.stack.length - 1].tagName === 'optgroup') {
        this.stack.pop();
      }
      return;
    }
    if ((name === 'td' || name === 'th') && (top === 'td' || top === 'th')) {
      this.stack.pop();
      return;
    }
    if (name === 'tr') {
      this.popWhileTagIn(['td', 'th', 'tr']);
      return;
    }
    if (name === 'tbody' || name === 'thead' || name === 'tfoot') {
      this.popWhileTagIn(['td', 'th', 'tr', 'tbody', 'thead', 'tfoot']);
      return;
    }
    if (HTML_CLOSES_P_TAGS.has(name) && top === 'p') {
      this.stack.pop();
    }
  }

  private popWhileTagIn(tags: string[]): void {
    while (this.stack.length > 0) {
      const top: string = this.stack[this.stack.length - 1].tagName;
      let hit: boolean = false;
      for (const tag of tags) {
        if (tag === top) {
          hit = true;
          break;
        }
      }
      if (!hit) {
        return;
      }
      this.stack.pop();
    }
  }
}

/** 容错 HTML 解析器（jsoup Jsoup.parse 的等价物） */
export class HtmlParser {
  /**
   * 解析 HTML，产出 `<html><head><body>` 骨架 + DOCUMENT 根。
   * @param html 原始 HTML（畸形亦可）
   * @param baseUri 基准地址，供 HtmlNode.absUrl 使用；留空表示不推导绝对地址
   */
  static parse(html: string, baseUri: string = ''): HtmlNode {
    const builder = new HtmlTreeBuilder(html, baseUri, false, true);
    return builder.run();
  }

  /**
   * 解析 XML（jsoup Parser.xmlParser 的等价物）：不建 html/head/body，标签大小写敏感，
   * 只有 `/>` 才自闭合，不做隐式闭合。用于 `<?xml` 开头的书源响应（RSS/Atom/OPDS）。
   */
  static parseXml(html: string, baseUri: string = ''): HtmlNode {
    const builder = new HtmlTreeBuilder(html, baseUri, true, false);
    return builder.run();
  }

  /**
   * 解析 HTML 片段：不建 html/head/body 骨架，返回只含解析结果的 DOCUMENT 根。
   * 对应 jsoup Jsoup.parseBodyFragment 的 body 内容层。
   */
  static parseFragment(html: string, baseUri: string = ''): HtmlNode {
    const builder = new HtmlTreeBuilder(html, baseUri, false, false);
    return builder.run();
  }

  /** 是否 XML 文档（对齐 AnalyzeByJSoup.parse 里的 `startsWith("<?xml", true)` 判断） */
  static isXmlDocument(text: string): boolean {
    const head: string = trimHtmlSpace(text.length > 64 ? text.substring(0, 64) : text).toLowerCase();
    return head.startsWith('<?xml');
  }

  /**
   * 按内容自动选解析器 —— AnalyzeByJSoup.parse(doc) 的等价入口：
   * `<?xml` 开头走 XML 解析，其余走容错 HTML 解析。
   */
  static parseAuto(text: string, baseUri: string = ''): HtmlNode {
    if (HtmlParser.isXmlDocument(text)) {
      return HtmlParser.parseXml(text, baseUri);
    }
    return HtmlParser.parse(text, baseUri);
  }
}
