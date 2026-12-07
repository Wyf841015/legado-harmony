/**
 * 书源 @js 表达式的**词法分析**（纯 ArkTS，零依赖，可在 Node 里断言）。
 *
 * ── 为什么自己做解释器，不用现成 JS 引擎 ──────────────────────────────
 * rule/js/JsEngine.ets 那套（ArkWeb 常驻隐藏页 + JavaScriptProxy）已经能跑真 JS，
 * 但它的 eval() 是 **async**（runJavaScript 只给 Promise），而下游接口是同步的：
 *     AnalyzeUrl.JsEvaluator.evalJs(script, bindings): string
 *     AnalyzeRule.JsBridgeLike.evalJs(script, bindings): string
 * @js 段经常出现在复合规则中间（`@css:.a@text@js:result.replace(...)`），
 * 要改成 async 就得把整条求值流水线重排；而 ArkTS 里没有「同步等待 Promise」的手段
 * （主线程不能阻塞、WebView 回调在别的线程）。所以同步路径必须有一个**同步 JS 求值器**。
 *
 * 覆盖面：书源 @js 实际写的是表达式 + 少量语句 + 字符串/数组方法 + java.xxx 内置，
 * 不是完整 JS。本解释器按这个子集实现，**不支持的一律显式报错**（不静默给错值）。
 *
 * 分工：
 *   JsLexer    源码 → Token 流（本文件）
 *   JsParser   Token → AST
 *   JsInterp   AST → 值（含内置方法与 java 桥）
 */

/** Token 类型 */
export enum JsTokenType {
  NUMBER = 0,
  STRING = 1,
  /** 模板串（含 ${} 分段，先按段存原文，由解释器再求值） */
  TEMPLATE = 2,
  IDENT = 3,
  KEYWORD = 4,
  PUNCT = 5,
  REGEX = 6,
  EOF = 7
}

/** 一个 Token */
export class JsToken {
  type: JsTokenType = JsTokenType.EOF;
  /** 原文（字符串/正则已去引号；模板串是原始内容） */
  text: string = '';
  /** 数值字面量的值 */
  num: number = 0;
  /** 源码位置（报错用，1 基） */
  line: number = 1;
  column: number = 1;
  /** 模板串的分段：奇数位是代码、偶数位是文本（由解释器按 ${} 切好） */
  parts: string[] = [];

  constructor(type: JsTokenType, text: string) {
    this.type = type;
    this.text = text;
  }

  isPunct(p: string): boolean {
    return this.type === JsTokenType.PUNCT && this.text === p;
  }

  isKeyword(k: string): boolean {
    return this.type === JsTokenType.KEYWORD && this.text === k;
  }
}

/** 词法错误（带位置，便于在书源调试里定位） */
export class JsSyntaxError extends Error {
  line: number = 1;
  column: number = 1;

  constructor(message: string, line: number = 1, column: number = 1) {
    super(message);
    this.name = 'JsSyntaxError';
    this.line = line;
    this.column = column;
  }

  /** 面向用户的描述 */
  describe(): string {
    return `JS 语法错误（第 ${this.line} 行第 ${this.column} 列）：${this.message}`;
  }
}

/** 关键字表（子集；不在这里的标识符一律当变量名） */
const KEYWORDS: string[] = [
  'var', 'let', 'const', 'function', 'return', 'if', 'else', 'for', 'while', 'do',
  'break', 'continue', 'new', 'typeof', 'instanceof', 'in', 'of', 'this',
  'true', 'false', 'null', 'undefined', 'void', 'delete', 'try', 'catch',
  'finally', 'throw', 'switch', 'case', 'class', 'default'
];

/**
 * 多字符运算符（**长的在前**，否则 `>` 会把 `>=` 切坏）。
 *
 * 注意：这里必须与 JsParser 的 ASSIGN_OPS 对齐。曾经漏了 `&=` `|=` `^=` 三个，
 * 结果是 lexer 把 `a &= b` 切成 `a` `&` `=`，parser 看到孤立的 `=` 直接报
 * 「无法解析的记号「=」」—— 一整段 jsLib 就此解析失败（红果短剧源就是这么挂的）。
 */
const PUNCTUATORS: string[] = [
  '>>>=', '===', '!==', '**=', '>>>', '...', '<<=', '>>=', '&&=', '||=', '??=',
  '==', '!=', '<=', '>=', '&&', '||', '??', '?.', '++', '--', '+=', '-=', '*=',
  '/=', '%=', '&=', '|=', '^=', '<<', '>>', '**', '=>',
  '+', '-', '*', '/', '%', '<', '>', '=', '!', '&', '|', '^', '~', '?', ':',
  '(', ')', '[', ']', '{', '}', ',', ';', '.', '#'
];

/** 正则字面量的前一个 token 只能是这些（否则 `/` 是除号） */
function allowsRegexAfter(prev: JsToken | null): boolean {
  if (prev === null) {
    return true;
  }
  if (prev.type === JsTokenType.NUMBER || prev.type === JsTokenType.STRING
    || prev.type === JsTokenType.TEMPLATE || prev.type === JsTokenType.REGEX) {
    return false;
  }
  if (prev.type === JsTokenType.IDENT) {
    // `a / b` 是除号；`return /re/` 之类由关键字分支处理
    return false;
  }
  if (prev.type === JsTokenType.KEYWORD) {
    return prev.text !== 'this' && prev.text !== 'true' && prev.text !== 'false'
      && prev.text !== 'null' && prev.text !== 'undefined';
  }
  if (prev.type === JsTokenType.PUNCT) {
    // `)` 后面是除号；`(`、`,`、`=` 等后面是正则
    return prev.text !== ')' && prev.text !== ']' && prev.text !== '}';
  }
  return true;
}

export class JsLexer {
  private src: string;
  private pos: number = 0;
  private line: number = 1;
  private col: number = 1;
  private tokens: JsToken[] = [];
  private prev: JsToken | null = null;

  constructor(source: string) {
    this.src = source === null || source === undefined ? '' : source;
  }

  /** 一次性切完（书源脚本都很短，不需要流式） */
  tokenize(): JsToken[] {
    while (this.pos < this.src.length) {
      this.skipSpaceAndComments();
      if (this.pos >= this.src.length) {
        break;
      }
      this.readOne();
    }
    const eof: JsToken = new JsToken(JsTokenType.EOF, '');
    eof.line = this.line;
    eof.column = this.col;
    this.tokens.push(eof);
    return this.tokens;
  }

  private ch(offset: number = 0): string {
    const at: number = this.pos + offset;
    return at < this.src.length ? this.src.charAt(at) : '';
  }

  private advance(count: number = 1): void {
    for (let i = 0; i < count; i++) {
      const c: string = this.ch();
      if (c === '\n') {
        this.line += 1;
        this.col = 1;
      } else {
        this.col += 1;
      }
      this.pos += 1;
    }
  }

  private skipSpaceAndComments(): void {
    while (this.pos < this.src.length) {
      const c: string = this.ch();
      if (c === ' ' || c === '\t' || c === '\r' || c === '\n' || c === '\u00a0') {
        this.advance();
        continue;
      }
      // // 行注释
      if (c === '/' && this.ch(1) === '/') {
        while (this.pos < this.src.length && this.ch() !== '\n') {
          this.advance();
        }
        continue;
      }
      // /* 块注释 */
      if (c === '/' && this.ch(1) === '*') {
        this.advance(2);
        while (this.pos < this.src.length && !(this.ch() === '*' && this.ch(1) === '/')) {
          this.advance();
        }
        if (this.pos < this.src.length) {
          this.advance(2);
        }
        continue;
      }
      break;
    }
  }

  private readOne(): void {
    const c: string = this.ch();
    const startLine: number = this.line;
    const startCol: number = this.col;

    // 数字
    if (isDigit(c) || (c === '.' && isDigit(this.ch(1)))) {
      this.readNumber(startLine, startCol);
      return;
    }
    // 字符串
    if (c === '"' || c === '\'') {
      this.readString(c, startLine, startCol);
      return;
    }
    // 模板串
    if (c === '`') {
      this.readTemplate(startLine, startCol);
      return;
    }
    // 标识符 / 关键字
    if (isIdentStart(c)) {
      this.readIdent(startLine, startCol);
      return;
    }
    // 正则
    if (c === '/' && allowsRegexAfter(this.prev)) {
      this.readRegex(startLine, startCol);
      return;
    }
    // 标点 / 运算符
    for (let i = 0; i < PUNCTUATORS.length; i++) {
      const p: string = PUNCTUATORS[i];
      if (this.src.startsWith(p, this.pos)) {
        const t: JsToken = new JsToken(JsTokenType.PUNCT, p);
        t.line = startLine;
        t.column = startCol;
        this.tokens.push(t);
        this.prev = t;
        this.advance(p.length);
        return;
      }
    }
    throw new JsSyntaxError(`无法识别的字符「${c}」`, startLine, startCol);
  }

  private readNumber(line: number, column: number): void {
    const begin: number = this.pos;
    // 0x / 0b / 0o
    if (this.ch() === '0') {
      const next: string = this.ch(1).toLowerCase();
      if (next === 'x' || next === 'b' || next === 'o') {
        this.advance(2);
        while (isHexOrDigit(this.ch())) {
          this.advance();
        }
        const raw: string = this.src.substring(begin, this.pos);
        const t: JsToken = new JsToken(JsTokenType.NUMBER, raw);
        t.num = parseJsNumber(raw);
        t.line = line;
        t.column = column;
        this.tokens.push(t);
        this.prev = t;
        return;
      }
    }
    while (isDigit(this.ch())) {
      this.advance();
    }
    if (this.ch() === '.') {
      this.advance();
      while (isDigit(this.ch())) {
        this.advance();
      }
    }
    const exp: string = this.ch().toLowerCase();
    if (exp === 'e') {
      const sign: string = this.ch(1);
      const signLen: number = (sign === '+' || sign === '-') ? 1 : 0;
      if (isDigit(this.ch(1 + signLen))) {
        this.advance(1 + signLen);
        while (isDigit(this.ch())) {
          this.advance();
        }
      }
    }
    const raw: string = this.src.substring(begin, this.pos);
    const t: JsToken = new JsToken(JsTokenType.NUMBER, raw);
    t.num = parseJsNumber(raw);
    t.line = line;
    t.column = column;
    this.tokens.push(t);
    this.prev = t;
  }

  private readString(quote: string, line: number, column: number): void {
    this.advance(); // 开引号
    let out: string = '';
    while (this.pos < this.src.length) {
      const c: string = this.ch();
      if (c === quote) {
        this.advance();
        const t: JsToken = new JsToken(JsTokenType.STRING, out);
        t.line = line;
        t.column = column;
        this.tokens.push(t);
        this.prev = t;
        return;
      }
      if (c === '\n') {
        // JS 里普通字符串不能跨行
        throw new JsSyntaxError('字符串未闭合（遇到换行）', line, column);
      }
      if (c === '\\') {
        out += this.readEscape();
        continue;
      }
      out += c;
      this.advance();
    }
    throw new JsSyntaxError('字符串未闭合（到达结尾）', line, column);
  }

  /** 读 \x 转义，返回实际字符 */
  private readEscape(): string {
    this.advance(); // 反斜杠
    const c: string = this.ch();
    switch (c) {
      case 'n': this.advance(); return '\n';
      case 't': this.advance(); return '\t';
      case 'r': this.advance(); return '\r';
      case 'b': this.advance(); return '\b';
      case 'f': this.advance(); return '\f';
      case 'v': this.advance(); return '\v';
      case '0': this.advance(); return '\u0000';
      case '\n': this.advance(); return ''; // 续行
      case 'x': {
        this.advance();
        const hex: string = this.src.substring(this.pos, this.pos + 2);
        if (!/^[0-9a-fA-F]{2}$/.test(hex)) {
          throw new JsSyntaxError(`\\x 转义不合法：${hex}`, this.line, this.col);
        }
        this.advance(2);
        return String.fromCharCode(parseInt(hex, 16));
      }
      case 'u': {
        this.advance();
        if (this.ch() === '{') {
          this.advance();
          let hex: string = '';
          while (this.pos < this.src.length && this.ch() !== '}') {
            hex += this.ch();
            this.advance();
          }
          this.advance(); // }
          const code: number = parseInt(hex, 16);
          return Number.isFinite(code) ? String.fromCodePoint(code) : '';
        }
        const hex4: string = this.src.substring(this.pos, this.pos + 4);
        if (!/^[0-9a-fA-F]{4}$/.test(hex4)) {
          throw new JsSyntaxError(`\\u 转义不合法：${hex4}`, this.line, this.col);
        }
        this.advance(4);
        return String.fromCharCode(parseInt(hex4, 16));
      }
      default: {
        // \' \" \\ \/ 等：原样返回该字符
        const ch: string = c;
        this.advance();
        return ch;
      }
    }
  }

  /**
   * 模板串：`a${x}b`
   * parts 存成 [文本, 代码, 文本, 代码, 文本]，偶数位是文本。
   */
  private readTemplate(line: number, column: number): void {
    this.advance(); // `
    const parts: string[] = [];
    let buf: string = '';
    while (this.pos < this.src.length) {
      const c: string = this.ch();
      if (c === '`') {
        this.advance();
        parts.push(buf);
        const t: JsToken = new JsToken(JsTokenType.TEMPLATE, this.src.substring(0, 0));
        t.parts = parts;
        t.line = line;
        t.column = column;
        this.tokens.push(t);
        this.prev = t;
        return;
      }
      if (c === '\\') {
        buf += this.readEscape();
        continue;
      }
      if (c === '$' && this.ch(1) === '{') {
        parts.push(buf);
        buf = '';
        this.advance(2); // ${
        const exprStart: number = this.pos;
        let depth: number = 1;
        while (this.pos < this.src.length) {
          const cc: string = this.ch();
          if (cc === '{') {
            depth += 1;
          } else if (cc === '}') {
            depth -= 1;
            if (depth === 0) {
              break;
            }
          } else if (cc === '`') {
            // 嵌套模板串：跳过整段
            this.skipNestedTemplate();
            continue;
          }
          this.advance();
        }
        parts.push(this.src.substring(exprStart, this.pos));
        this.advance(); // }
        continue;
      }
      buf += c;
      this.advance();
    }
    throw new JsSyntaxError('模板串未闭合', line, column);
  }

  private skipNestedTemplate(): void {
    this.advance(); // `
    while (this.pos < this.src.length) {
      const c: string = this.ch();
      if (c === '\\') {
        this.advance(2);
        continue;
      }
      if (c === '`') {
        this.advance();
        return;
      }
      this.advance();
    }
  }

  private readIdent(line: number, column: number): void {
    const begin: number = this.pos;
    while (this.pos < this.src.length && isIdentPart(this.ch())) {
      this.advance();
    }
    const word: string = this.src.substring(begin, this.pos);
    const isKw: boolean = KEYWORDS.indexOf(word) >= 0;
    const t: JsToken = new JsToken(isKw ? JsTokenType.KEYWORD : JsTokenType.IDENT, word);
    t.line = line;
    t.column = column;
    this.tokens.push(t);
    this.prev = t;
  }

  private readRegex(line: number, column: number): void {
    this.advance(); // /
    let body: string = '';
    let inClass: boolean = false;
    while (this.pos < this.src.length) {
      const c: string = this.ch();
      if (c === '\\') {
        body += c + this.ch(1);
        this.advance(2);
        continue;
      }
      if (c === '[') {
        inClass = true;
      } else if (c === ']') {
        inClass = false;
      } else if (c === '/' && !inClass) {
        this.advance();
        // flags
        let flags: string = '';
        while (/[a-zA-Z]/.test(this.ch())) {
          flags += this.ch();
          this.advance();
        }
        const t: JsToken = new JsToken(JsTokenType.REGEX, body);
        t.parts = [flags];
        t.line = line;
        t.column = column;
        this.tokens.push(t);
        this.prev = t;
        return;
      } else if (c === '\n') {
        throw new JsSyntaxError('正则字面量未闭合', line, column);
      }
      body += c;
      this.advance();
    }
    throw new JsSyntaxError('正则字面量未闭合（到达结尾）', line, column);
  }
}

function isDigit(c: string): boolean {
  return c.length === 1 && c >= '0' && c <= '9';
}

function isHexOrDigit(c: string): boolean {
  if (c.length !== 1) {
    return false;
  }
  return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

function isIdentStart(c: string): boolean {
  if (c.length !== 1) {
    return false;
  }
  return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c === '_' || c === '$'
    || c.charCodeAt(0) > 127;
}

function isIdentPart(c: string): boolean {
  return isIdentStart(c) || isDigit(c);
}

/** 数字字面量解析（支持 0x/0b/0o/小数/指数） */
export function parseJsNumber(raw: string): number {
  const lower: string = raw.toLowerCase();
  if (lower.startsWith('0x')) {
    return parseInt(raw.substring(2), 16);
  }
  if (lower.startsWith('0b')) {
    return parseInt(raw.substring(2), 2);
  }
  if (lower.startsWith('0o')) {
    return parseInt(raw.substring(2), 8);
  }
  return parseFloat(raw);
}

/** 便捷入口：源码 → Token 流 */
export function tokenizeJs(source: string): JsToken[] {
  return new JsLexer(source).tokenize();
}
