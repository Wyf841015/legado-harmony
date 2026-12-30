/**
 * @js 解释器 · 语法分析（Token 流 → AST）。
 *
 * 只覆盖书源 @js 实际会写的子集，但**运算符优先级必须完整正确** ——
 * 书源里大量出现 `a + b * c`、`x ? y : z`、`a && b || c` 这类组合，
 * 优先级错一个就会静默算出错误的值（表现为"规则不生效"而不是报错）。
 *
 * 支持的语句：var/let/const、表达式语句、if/else、for、for-of、while、return、
 *             break/continue、throw、try/catch/finally、块、function 声明
 * 支持的表达式：字面量、数组/对象字面量、模板串、正则、成员访问、下标、调用、
 *             new、一元/二元/三元、赋值（含复合赋值）、自增自减、箭头函数、
 *             函数表达式、展开、in/of、typeof/void/delete
 *
 * 明确不支持（会抛 JsSyntaxError，不静默给错值）：class、解构、async/await、
 * generator、标签语句、with、switch 的 fallthrough 语义（switch 只做顺序匹配）。
 */
import { JsToken, JsTokenType, JsSyntaxError, tokenizeJs } from './JsLexer';

/** AST 节点类型 */
export enum JsNodeType {
  // 字面量
  NUMBER = 0, STRING = 1, TEMPLATE = 2, REGEX = 3, BOOLEAN = 4, NULL = 5, UNDEFINED = 6,
  // 容器
  ARRAY = 7, OBJECT = 8,
  // 引用与访问
  IDENT = 9, MEMBER = 10, INDEX = 11, CALL = 12, NEW = 13,
  // 运算
  UNARY = 14, BINARY = 15, LOGICAL = 16, CONDITIONAL = 17, ASSIGN = 18,
  UPDATE = 19, SEQUENCE = 20, SPREAD = 21,
  // 函数
  ARROW = 22, FUNCTION = 23,
  // 语句
  PROGRAM = 24, BLOCK = 25, VAR_DECL = 26, EXPR_STMT = 27, IF = 28, FOR = 29,
  FOR_IN = 30, WHILE = 31, RETURN = 32, BREAK = 33, CONTINUE = 34, THROW = 35,
  TRY = 36, EMPTY = 37,
  // 补充语法（书源实际会用到，按使用源数排序：解构 18 / switch 7 / class 3 / do-while 1）
  SWITCH = 38, DO_WHILE = 39,
  /** 解构模式：text 是 '{' 或 '['，children 是目标标识符，keys 是对应的源属性名 */
  DESTRUCT = 40,
  /**
   * class 声明。结构：
   *   text        = 类名
   *   children[0] = constructor 的语句块（没有 constructor 时是空 BLOCK）
   *   keys[i]     = 方法名（第 i 个方法）
   *   children[i+1] = 第 i 个方法的语句块
   */
  CLASS = 41
}

/** AST 节点（用一个通用类装，避免 30 个类在 ArkTS 里互相引用） */
export class JsNode {
  type: JsNodeType;
  /** 原文（数字/字符串字面量/标识符名/运算符） */
  text: string = '';
  /** 数值 */
  num: number = 0;
  /** 布尔 / 其他标记 */
  flag: boolean = false;
  /** 子节点：语义按节点类型解释（call 是 [callee, arg1, arg2...]） */
  children: JsNode[] = [];
  /** 模板串分段（与 children 对应：偶数位是文本节点，奇数位是表达式节点） */
  parts: JsNode[] = [];
  /** 对象字面量的键（与 children 一一对应） */
  keys: string[] = [];
  /** 行号（报错定位） */
  line: number = 1;

  constructor(type: JsNodeType) {
    this.type = type;
  }
}

/** 二元运算符优先级（数字越大越紧） */
const BINARY_PRECEDENCE: Map<string, number> = buildPrecedence();

function buildPrecedence(): Map<string, number> {
  const m: Map<string, number> = new Map<string, number>();
  m.set('||', 1);
  m.set('??', 2);
  m.set('&&', 3);
  m.set('|', 4);
  m.set('^', 5);
  m.set('&', 6);
  m.set('==', 7);
  m.set('!=', 7);
  m.set('===', 7);
  m.set('!==', 7);
  m.set('<', 8);
  m.set('>', 8);
  m.set('<=', 8);
  m.set('>=', 8);
  m.set('in', 8);
  m.set('instanceof', 8);
  m.set('<<', 9);
  m.set('>>', 9);
  m.set('>>>', 9);
  m.set('+', 10);
  m.set('-', 10);
  m.set('*', 11);
  m.set('/', 11);
  m.set('%', 11);
  m.set('**', 12);
  return m;
}

const ASSIGN_OPS: string[] = ['=', '+=', '-=', '*=', '/=', '%=', '**=', '<<=', '>>=',
  '>>>=', '&=', '|=', '^=', '&&=', '||=', '??='];

/** 逻辑运算（短路语义与普通二元不同，单独成节点） */
const LOGICAL_OPS: string[] = ['&&', '||', '??'];

export class JsParser {
  private tokens: JsToken[];
  private pos: number = 0;

  constructor(tokens: JsToken[]) {
    this.tokens = tokens;
  }

  /** 源码 → 顶层程序节点 */
  static parse(source: string): JsNode {
    const parser: JsParser = new JsParser(tokenizeJs(source));
    return parser.parseProgram();
  }

  private peek(offset: number = 0): JsToken {
    const at: number = this.pos + offset;
    return at < this.tokens.length ? this.tokens[at] : this.tokens[this.tokens.length - 1];
  }

  private next(): JsToken {
    const t: JsToken = this.peek();
    if (this.pos < this.tokens.length - 1) {
      this.pos += 1;
    }
    return t;
  }

  private atEnd(): boolean {
    return this.peek().type === JsTokenType.EOF;
  }

  private accept(text: string): boolean {
    const t: JsToken = this.peek();
    if ((t.type === JsTokenType.PUNCT || t.type === JsTokenType.KEYWORD) && t.text === text) {
      this.next();
      return true;
    }
    return false;
  }

  private expect(text: string): JsToken {
    const t: JsToken = this.peek();
    if ((t.type === JsTokenType.PUNCT || t.type === JsTokenType.KEYWORD) && t.text === text) {
      return this.next();
    }
    throw this.error(`期望「${text}」，实际是「${t.text.length > 0 ? t.text : '结尾'}」`);
  }

  private error(message: string): JsSyntaxError {
    const t: JsToken = this.peek();
    return new JsSyntaxError(message, t.line, t.column);
  }

  /* ═════════════ 语句 ═════════════ */

  private parseProgram(): JsNode {
    const program: JsNode = new JsNode(JsNodeType.PROGRAM);
    while (!this.atEnd()) {
      program.children.push(this.parseStatement());
    }
    return program;
  }

  private parseStatement(): JsNode {
    const t: JsToken = this.peek();

    if (t.isPunct(';')) {
      this.next();
      return new JsNode(JsNodeType.EMPTY);
    }
    if (t.isPunct('{')) {
      return this.parseBlock();
    }
    if (t.isKeyword('var') || t.isKeyword('let') || t.isKeyword('const')) {
      const decl: JsNode = this.parseVarDecl();
      this.accept(';');
      return decl;
    }
    if (t.isKeyword('if')) {
      return this.parseIf();
    }
    if (t.isKeyword('for')) {
      return this.parseFor();
    }
    if (t.isKeyword('while')) {
      return this.parseWhile();
    }
    if (t.isKeyword('switch')) {
      return this.parseSwitch();
    }
    if (t.isKeyword('do')) {
      return this.parseDoWhile();
    }
    if (t.isKeyword('class')) {
      return this.parseClass();
    }
    if (t.isKeyword('return')) {
      this.next();
      const node: JsNode = new JsNode(JsNodeType.RETURN);
      node.line = t.line;
      if (!this.peek().isPunct(';') && !this.peek().isPunct('}') && !this.atEnd()) {
        node.children.push(this.parseExpression());
      }
      this.accept(';');
      return node;
    }
    if (t.isKeyword('break')) {
      this.next();
      this.accept(';');
      const node: JsNode = new JsNode(JsNodeType.BREAK);
      node.line = t.line;
      return node;
    }
    if (t.isKeyword('continue')) {
      this.next();
      this.accept(';');
      const node: JsNode = new JsNode(JsNodeType.CONTINUE);
      node.line = t.line;
      return node;
    }
    if (t.isKeyword('throw')) {
      this.next();
      const node: JsNode = new JsNode(JsNodeType.THROW);
      node.line = t.line;
      node.children.push(this.parseExpression());
      this.accept(';');
      return node;
    }
    if (t.isKeyword('try')) {
      return this.parseTry();
    }
    if (t.isKeyword('function')) {
      // function 声明：挂到作用域上的函数表达式（flag=true 表示声明形式）
      const fn: JsNode = this.parseFunction(false);
      fn.flag = true;
      return fn;
    }

    const expr: JsNode = this.parseExpression();
    this.accept(';');
    const stmt: JsNode = new JsNode(JsNodeType.EXPR_STMT);
    stmt.line = expr.line;
    stmt.children.push(expr);
    return stmt;
  }

  private parseBlock(): JsNode {
    this.expect('{');
    const block: JsNode = new JsNode(JsNodeType.BLOCK);
    while (!this.atEnd() && !this.peek().isPunct('}')) {
      block.children.push(this.parseStatement());
    }
    this.expect('}');
    return block;
  }

  private parseVarDecl(): JsNode {
    const keyword: JsToken = this.next(); // var/let/const
    const node: JsNode = new JsNode(JsNodeType.VAR_DECL);
    node.text = keyword.text;
    node.line = keyword.line;
    while (true) {
      const nameTok: JsToken = this.peek();
      let target: JsNode;
      if (nameTok.isPunct('{') || nameTok.isPunct('[')) {
        // 解构声明：const {a, b: c} = obj / const [x, y] = arr
        target = this.parseDestructPattern();
      } else {
        if (nameTok.type !== JsTokenType.IDENT) {
          throw this.error('变量声明缺少名字');
        }
        this.next();
        target = new JsNode(JsNodeType.IDENT);
        target.text = nameTok.text;
        target.line = nameTok.line;
      }
      node.children.push(target);
      let init: JsNode | null = null;
      if (this.accept('=')) {
        init = this.parseAssign();
      } else {
        init = new JsNode(JsNodeType.UNDEFINED);
      }
      node.parts.push(init);
      if (!this.accept(',')) {
        break;
      }
    }
    return node;
  }

  /**
   * 解析解构模式。
   *
   * 支持三种写法（书源里实际出现的）：
   *   const {a, b} = obj            → children=[a,b]       keys=['a','b']
   *   const {a: x} = obj            → children=[x]         keys=['a']
   *   const {a = 1} = obj           → 默认值放在 parts 同下标
   *   const [x, y] = arr            → text='['，keys 存下标字符串
   *
   * 嵌套解构（const {a: {b}}）也支持：children 里可以再是 DESTRUCT。
   */
  private parseDestructPattern(): JsNode {
    const open: JsToken = this.next();          // '{' 或 '['
    const isArray: boolean = open.isPunct('[');
    const node: JsNode = new JsNode(JsNodeType.DESTRUCT);
    node.text = isArray ? '[' : '{';
    node.line = open.line;
    const close: string = isArray ? ']' : '}';
    while (!this.peek().isPunct(close) && !this.atEnd()) {
      if (this.accept(',')) {
        continue;   // 空位（只对数组有意义，记成 undefined 占位）
        continue;
      }
      // 数组模式按「当前位置」取下标，对象模式按键名
      let key: string = isArray ? `${node.children.length}` : '';
      let target: JsNode;
      const t: JsToken = this.peek();
      if (t.isPunct('{') || t.isPunct('[')) {
        // 嵌套解构
        target = this.parseDestructPattern();
      } else if (t.type === JsTokenType.NUMBER && isArray) {
        // [0, 1] 这种按下标取（少见，但合法）
        this.next();
        key = t.text;
        target = new JsNode(JsNodeType.IDENT);
        target.text = t.text;
        target.line = t.line;
      } else if (t.type === JsTokenType.IDENT || t.type === JsTokenType.STRING) {
        this.next();
        if (!isArray) {
          key = t.text;
        }
        if (this.accept(':')) {
          // {a: x} —— 左值是源属性名，右值是目标变量
          const nameTok: JsToken = this.peek();
          if (nameTok.isPunct('{') || nameTok.isPunct('[')) {
            target = this.parseDestructPattern();
          } else {
            if (nameTok.type !== JsTokenType.IDENT) {
              throw this.error('解构重命名后缺少变量名');
            }
            this.next();
            target = new JsNode(JsNodeType.IDENT);
            target.text = nameTok.text;
            target.line = nameTok.line;
          }
        } else {
          target = new JsNode(JsNodeType.IDENT);
          target.text = t.text;
          target.line = t.line;
        }
      } else {
        throw this.error(`解构模式中出现意外记号「${t.text}」`);
      }
      let defaultValue: JsNode = new JsNode(JsNodeType.UNDEFINED);
      if (this.accept('=')) {
        defaultValue = this.parseAssign();
      }
      node.keys.push(key);
      node.children.push(target);
      node.parts.push(defaultValue);
      if (!this.accept(',')) {
        break;
      }
    }
    if (!this.peek().isPunct(close)) {
      throw this.error(`解构模式缺少 ${close}`);
    }
    this.next();
    return node;
  }

  private parseIf(): JsNode {
    this.expect('if');
    this.expect('(');
    const cond: JsNode = this.parseExpression();
    this.expect(')');
    const node: JsNode = new JsNode(JsNodeType.IF);
    node.children.push(cond);
    node.children.push(this.parseStatement());
    if (this.peek().isKeyword('else')) {
      this.next();
      node.children.push(this.parseStatement());
    }
    return node;
  }

  private parseWhile(): JsNode {
    this.expect('while');
    this.expect('(');
    const cond: JsNode = this.parseExpression();
    this.expect(')');
    const node: JsNode = new JsNode(JsNodeType.WHILE);
    node.children.push(cond);
    node.children.push(this.parseStatement());
    return node;
  }

  private parseFor(): JsNode {
    this.expect('for');
    this.expect('(');

    // for...of / for...in：先尝试解析一个声明或标识符
    const startPos: number = this.pos;
    let forVar: JsNode | null = null;
    const t: JsToken = this.peek();
    if (t.isKeyword('var') || t.isKeyword('let') || t.isKeyword('const')) {
      this.next();
      const nameTok: JsToken = this.next();
      if (nameTok.type !== JsTokenType.IDENT) {
        throw this.error('for 循环变量缺少名字');
      }
      forVar = new JsNode(JsNodeType.IDENT);
      forVar.text = nameTok.text;
    } else if (t.type === JsTokenType.IDENT) {
      this.next();
      forVar = new JsNode(JsNodeType.IDENT);
      forVar.text = t.text;
    }

    if (forVar !== null) {
      const isOf: boolean = this.peek().isKeyword('of');
      const isIn: boolean = this.peek().isKeyword('in');
      if (isOf || isIn) {
        this.next();
        const iterable: JsNode = this.parseExpression();
        this.expect(')');
        const node: JsNode = new JsNode(JsNodeType.FOR_IN);
        node.flag = isOf; // true=of（值），false=in（键）
        node.children.push(forVar);
        node.children.push(iterable);
        node.children.push(this.parseStatement());
        return node;
      }
    }
    // 不是 for-of/in，回退按经典 for 解析
    this.pos = startPos;

    const node: JsNode = new JsNode(JsNodeType.FOR);
    // init
    if (this.peek().isPunct(';')) {
      node.children.push(new JsNode(JsNodeType.EMPTY));
      this.next();
    } else if (this.peek().isKeyword('var') || this.peek().isKeyword('let')
      || this.peek().isKeyword('const')) {
      node.children.push(this.parseVarDecl());
      this.expect(';');
    } else {
      const initExpr: JsNode = this.parseExpression();
      node.children.push(initExpr);
      this.expect(';');
    }
    // test
    if (this.peek().isPunct(';')) {
      node.children.push(new JsNode(JsNodeType.EMPTY));
      this.next();
    } else {
      node.children.push(this.parseExpression());
      this.expect(';');
    }
    // update
    if (this.peek().isPunct(')')) {
      node.children.push(new JsNode(JsNodeType.EMPTY));
    } else {
      node.children.push(this.parseExpression());
    }
    this.expect(')');
    node.children.push(this.parseStatement());
    return node;
  }

  private parseTry(): JsNode {
    this.expect('try');
    const node: JsNode = new JsNode(JsNodeType.TRY);
    // node.text 记「有哪些子句」：'c' = 有 catch，'f' = 有 finally，可组合成 'cf'。
    // 只靠 parts 猜不行：`try{}finally{}`（无 catch）时 parts=[UNDEF]，与
    // `catch{}`（无参数）长得一样，解释器于是把 finally 块当成 catch 块跳过。
    let clauses: string = '';
    node.children.push(this.parseBlock());
    if (this.peek().isKeyword('catch')) {
      this.next();
      let param: JsNode = new JsNode(JsNodeType.UNDEFINED);
      if (this.accept('(')) {
        const nameTok: JsToken = this.next();
        param = new JsNode(JsNodeType.IDENT);
        param.text = nameTok.text;
        this.expect(')');
      }
      node.parts.push(param);
      node.children.push(this.parseBlock());
      clauses += 'c';
    }
    if (this.peek().isKeyword('finally')) {
      this.next();
      node.parts.push(new JsNode(JsNodeType.UNDEFINED));
      node.children.push(this.parseBlock());
      clauses += 'f';
    }
    node.text = clauses;
    return node;
  }

  /* ═════════════ 表达式 ═════════════ */

  /** 完整表达式（含逗号序列） */
  private parseExpression(): JsNode {
    let first: JsNode = this.parseAssign();
    if (!this.peek().isPunct(',')) {
      return first;
    }
    const seq: JsNode = new JsNode(JsNodeType.SEQUENCE);
    seq.line = first.line;
    seq.children.push(first);
    while (this.accept(',')) {
      seq.children.push(this.parseAssign());
    }
    return seq;
  }

  private parseAssign(): JsNode {
    const left: JsNode = this.parseConditional();
    const t: JsToken = this.peek();
    if (t.type === JsTokenType.PUNCT && ASSIGN_OPS.indexOf(t.text) >= 0) {
      this.next();
      const node: JsNode = new JsNode(JsNodeType.ASSIGN);
      node.text = t.text;
      node.line = t.line;
      node.children.push(left);
      node.children.push(this.parseAssign()); // 右结合
      return node;
    }
    return left;
  }

  private parseConditional(): JsNode {
    const cond: JsNode = this.parseBinary(1);
    if (this.peek().isPunct('?')) {
      this.next();
      const node: JsNode = new JsNode(JsNodeType.CONDITIONAL);
      node.line = cond.line;
      node.children.push(cond);
      node.children.push(this.parseAssign());
      this.expect(':');
      node.children.push(this.parseAssign());
      return node;
    }
    return cond;
  }

  /** 优先级爬升 */
  private parseBinary(minPrec: number): JsNode {
    let left: JsNode = this.parseUnary();
    while (true) {
      const t: JsToken = this.peek();
      const op: string = t.text;
      const isOp: boolean = (t.type === JsTokenType.PUNCT || t.type === JsTokenType.KEYWORD)
        && BINARY_PRECEDENCE.has(op);
      if (!isOp) {
        return left;
      }
      const prec: number = BINARY_PRECEDENCE.get(op) as number;
      if (prec < minPrec) {
        return left;
      }
      this.next();
      // ** 是右结合
      const nextMin: number = op === '**' ? prec : prec + 1;
      const right: JsNode = this.parseBinary(nextMin);
      const isLogical: boolean = LOGICAL_OPS.indexOf(op) >= 0;
      const node: JsNode = new JsNode(isLogical ? JsNodeType.LOGICAL : JsNodeType.BINARY);
      node.text = op;
      node.line = t.line;
      node.children.push(left);
      node.children.push(right);
      left = node;
    }
  }

  private parseUnary(): JsNode {
    const t: JsToken = this.peek();
    if (t.isPunct('!') || t.isPunct('-') || t.isPunct('+') || t.isPunct('~')) {
      this.next();
      const node: JsNode = new JsNode(JsNodeType.UNARY);
      node.text = t.text;
      node.line = t.line;
      node.children.push(this.parseUnary());
      return node;
    }
    if (t.isKeyword('typeof') || t.isKeyword('void') || t.isKeyword('delete')) {
      this.next();
      const node: JsNode = new JsNode(JsNodeType.UNARY);
      node.text = t.text;
      node.line = t.line;
      node.children.push(this.parseUnary());
      return node;
    }
    if (t.isPunct('++') || t.isPunct('--')) {
      this.next();
      const node: JsNode = new JsNode(JsNodeType.UPDATE);
      node.text = t.text;
      node.flag = true; // 前缀
      node.line = t.line;
      node.children.push(this.parseUnary());
      return node;
    }
    return this.parsePostfix();
  }

  private parsePostfix(): JsNode {
    let node: JsNode = this.parseCallOrMember();
    while (true) {
      const t: JsToken = this.peek();
      if (t.isPunct('++') || t.isPunct('--')) {
        this.next();
        const upd: JsNode = new JsNode(JsNodeType.UPDATE);
        upd.text = t.text;
        upd.flag = false; // 后缀
        upd.line = t.line;
        upd.children.push(node);
        node = upd;
        continue;
      }
      break;
    }
    return node;
  }

  /** 成员访问 / 下标 / 调用链，以及箭头函数的识别 */
  private parseCallOrMember(): JsNode {
    // 箭头函数：`x => ...` 或 `(a,b) => ...`
    const arrow: JsNode | null = this.tryParseArrow();
    if (arrow !== null) {
      return arrow;
    }

    let node: JsNode = this.parsePrimary();
    while (true) {
      const t: JsToken = this.peek();
      if (t.isPunct('.')) {
        this.next();
        const nameTok: JsToken = this.next();
        const member: JsNode = new JsNode(JsNodeType.MEMBER);
        member.text = nameTok.text;
        member.line = t.line;
        member.children.push(node);
        node = member;
        continue;
      }
      if (t.isPunct('?.')) {
        this.next();
        // a?.b 或 a?.[x] 或 a?.(x) —— 子集只支持属性/下标
        if (this.peek().isPunct('[')) {
          this.next();
          const index: JsNode = this.parseExpression();
          this.expect(']');
          const node2: JsNode = new JsNode(JsNodeType.INDEX);
          node2.flag = true; // 可选链
          node2.children.push(node);
          node2.children.push(index);
          node = node2;
          continue;
        }
        const nameTok: JsToken = this.next();
        const member: JsNode = new JsNode(JsNodeType.MEMBER);
        member.text = nameTok.text;
        member.flag = true; // 可选链
        member.children.push(node);
        node = member;
        continue;
      }
      if (t.isPunct('[')) {
        this.next();
        const index: JsNode = this.parseExpression();
        this.expect(']');
        const idx: JsNode = new JsNode(JsNodeType.INDEX);
        idx.line = t.line;
        idx.children.push(node);
        idx.children.push(index);
        node = idx;
        continue;
      }
      if (t.isPunct('(')) {
        this.next();
        const call: JsNode = new JsNode(JsNodeType.CALL);
        call.line = t.line;
        call.children.push(node);
        while (!this.atEnd() && !this.peek().isPunct(')')) {
          if (this.peek().isPunct('...')) {
            this.next();
            const spread: JsNode = new JsNode(JsNodeType.SPREAD);
            spread.children.push(this.parseAssign());
            call.children.push(spread);
          } else {
            call.children.push(this.parseAssign());
          }
          if (!this.accept(',')) {
            break;
          }
        }
        this.expect(')');
        node = call;
        continue;
      }
      break;
    }
    return node;
  }

  /**
   * 尝试按箭头函数解析；不是箭头函数则回退（不改动 pos）。
   *   x => expr
   *   (a, b) => expr
   *   (a = 1) => expr （默认值按调用时 undefined 处理）
   */
  private tryParseArrow(): JsNode | null {
    const start: number = this.pos;
    const t: JsToken = this.peek();
    const params: string[] = [];

    if (t.type === JsTokenType.IDENT && this.peek(1).isPunct('=>')) {
      params.push(t.text);
      this.next();
      this.next(); // =>
    } else if (t.isPunct('(')) {
      // 先看括号内是否是「标识符列表」，且右括号后紧跟 =>
      let probe: number = this.pos;
      const saved: number = this.pos;
      this.next(); // (
      let okShape: boolean = true;
      while (!this.atEnd() && !this.peek().isPunct(')')) {
        const p: JsToken = this.peek();
        if (p.type !== JsTokenType.IDENT) {
          okShape = false;
          break;
        }
        params.push(p.text);
        this.next();
        // 默认值 / 解构一律不支持
        if (this.peek().isPunct('=') || this.peek().isPunct('{') || this.peek().isPunct('[')) {
          okShape = false;
          break;
        }
        if (this.peek().isPunct(',')) {
          this.next();
          continue;
        }
        break;
      }
      if (okShape && this.peek().isPunct(')') && this.peek(1).isPunct('=>')) {
        this.next(); // )
        this.next(); // =>
      } else {
        this.pos = saved;
        return null;
      }
    } else {
      return null;
    }

    const node: JsNode = new JsNode(JsNodeType.ARROW);
    node.line = this.tokens[start].line;
    node.keys = params;
    // 主体：表达式或块
    if (this.peek().isPunct('{')) {
      node.flag = true; // 块体
      node.children.push(this.parseBlock());
    } else {
      node.children.push(this.parseAssign());
    }
    return node;
  }

  /**
   * switch (expr) { case v: ... default: ... }
   *
   * 节点结构：
   *   children[0]       = 判别式
   *   text              = 'default' 时表示存在 default 分支（值为分支下标）
   *   children[1..]     = 各分支的语句块（BLOCK）
   *   keys              = 与分支一一对应的 case 值（default 记为 '\u0000default'）
   */
  private parseSwitch(): JsNode {
    const kw: JsToken = this.next();  // switch
    const node: JsNode = new JsNode(JsNodeType.SWITCH);
    node.line = kw.line;
    this.expect('(');
    node.children.push(this.parseExpression());
    // parts 与 children 必须下标对齐：children[0] 是判别式，parts[0] 也要占位
    node.parts.push(new JsNode(JsNodeType.UNDEFINED));
    this.expect(')');
    this.expect('{');
    let defaultIndex: number = -1;
    while (!this.peek().isPunct('}') && !this.atEnd()) {
      const t: JsToken = this.peek();
      if (t.isKeyword('case')) {
        this.next();
        const body: JsNode = new JsNode(JsNodeType.BLOCK);
        // case 值先记到 keys，等 children 对齐后一起 push
        node.keys.push('');
        node.children.push(body);
        const caseValue: JsNode = this.parseExpression();
        // 用 parts 存 case 值（parts 与 children 一一对应）
        node.parts.push(caseValue);
        this.expect(':');
        this.parseSwitchBody(body);
      } else if (t.isKeyword('default')) {
        this.next();
        const body: JsNode = new JsNode(JsNodeType.BLOCK);
        defaultIndex = node.children.length;
        node.keys.push('\u0000default');
        node.children.push(body);
        node.parts.push(new JsNode(JsNodeType.UNDEFINED));
        this.expect(':');
        this.parseSwitchBody(body);
      } else {
        throw this.error(`switch 内出现意外记号「${t.text}」（第 ${t.line} 行）`);
      }
    }
    this.expect('}');
    node.num = defaultIndex;
    return node;
  }

  /** 收集一个 case 分支下的语句，直到下一个 case/default/} */
  private parseSwitchBody(block: JsNode): void {
    while (!this.atEnd()) {
      const t: JsToken = this.peek();
      if (t.isPunct('}') || t.isKeyword('case') || t.isKeyword('default')) {
        return;
      }
      block.children.push(this.parseStatement());
    }
  }

  /** do { ... } while (cond); */
  private parseDoWhile(): JsNode {
    const kw: JsToken = this.next();  // do
    const node: JsNode = new JsNode(JsNodeType.DO_WHILE);
    node.line = kw.line;
    node.children.push(this.parseStatement());   // 循环体
    if (!this.peek().isKeyword('while')) {
      throw this.error(`do 语句缺少配对的 while（第 ${this.peek().line} 行）`);
    }
    this.next();
    this.expect('(');
    node.children.push(this.parseExpression());  // 条件
    this.expect(')');
    this.accept(';');
    return node;
  }

  /**
   * class A { constructor(){...} m1(){...} m2(){...} }
   *
   * 只支持书源里会出现的写法：constructor + 普通方法（不支持继承、static、getter/setter、
   * 计算属性名）。方法体内部照常用 this。
   */
  private parseClass(): JsNode {
    const kw: JsToken = this.next();   // class
    const node: JsNode = new JsNode(JsNodeType.CLASS);
    node.line = kw.line;
    const nameTok: JsToken = this.peek();
    if (nameTok.type !== JsTokenType.IDENT) {
      throw this.error('class 缺少类名');
    }
    this.next();
    node.text = nameTok.text;
    this.expect('{');
    // children[0] 预留给 constructor
    let ctorBody: JsNode | null = null;
    const methodNames: string[] = [];
    const methodBodies: JsNode[] = [];
    while (!this.peek().isPunct('}') && !this.atEnd()) {
      const keyTok: JsToken = this.peek();
      if (keyTok.type !== JsTokenType.IDENT && keyTok.type !== JsTokenType.STRING) {
        throw this.error(`class 内出现意外记号「${keyTok.text}」`);
      }
      this.next();
      const memName: string = keyTok.text;
      this.expect('(');
      const params: JsNode = new JsNode(JsNodeType.PROGRAM);
      while (!this.peek().isPunct(')') && !this.atEnd()) {
        const pTok: JsToken = this.peek();
        if (pTok.type === JsTokenType.IDENT) {
          const p: JsNode = new JsNode(JsNodeType.IDENT);
          p.text = pTok.text;
          params.children.push(p);
          this.next();
        } else {
          this.next();   // 跳过默认值/解构参数（书源极少用）
        }
        if (!this.accept(',')) {
          break;
        }
      }
      this.expect(')');
      const body: JsNode = new JsNode(JsNodeType.BLOCK);
      if (this.peek().isPunct('{')) {
        body.children.push(this.parseStatement());
      } else {
        this.accept(';');
      }
      if (memName === 'constructor') {
        ctorBody = body;
        // 形参名留给 instantiateClass 绑参用
        for (let pi = 0; pi < params.children.length; pi++) {
          node.parts.push(params.children[pi]);
        }
      } else {
        methodNames.push(memName);
        methodBodies.push(body);
      }
    }
    this.expect('}');
    node.children.push(ctorBody === null ? new JsNode(JsNodeType.BLOCK) : ctorBody);
    for (let i = 0; i < methodNames.length; i++) {
      node.keys.push(methodNames[i]);
      node.children.push(methodBodies[i]);
    }
    return node;
  }

  private parsePrimary(): JsNode {
    const t: JsToken = this.peek();

    if (t.type === JsTokenType.NUMBER) {
      this.next();
      const node: JsNode = new JsNode(JsNodeType.NUMBER);
      node.num = t.num;
      node.text = t.text;
      node.line = t.line;
      return node;
    }
    if (t.type === JsTokenType.STRING) {
      this.next();
      const node: JsNode = new JsNode(JsNodeType.STRING);
      node.text = t.text;
      node.line = t.line;
      return node;
    }
    if (t.type === JsTokenType.TEMPLATE) {
      this.next();
      const node: JsNode = new JsNode(JsNodeType.TEMPLATE);
      node.line = t.line;
      // parts 偶数位文本、奇数位代码 → 交替存文本节点与表达式节点
      for (let i = 0; i < t.parts.length; i++) {
        if (i % 2 === 0) {
          const textNode: JsNode = new JsNode(JsNodeType.STRING);
          textNode.text = t.parts[i];
          node.parts.push(textNode);
        } else {
          const sub: JsNode = JsParser.parse(t.parts[i]);
          // 取程序里唯一一条语句的表达式
          const expr: JsNode = extractSingleExpression(sub, t.line);
          node.parts.push(expr);
        }
      }
      return node;
    }
    if (t.type === JsTokenType.REGEX) {
      this.next();
      const node: JsNode = new JsNode(JsNodeType.REGEX);
      node.text = t.text;
      node.parts.push(textNodeOf(t.parts.length > 0 ? t.parts[0] : ''));
      node.line = t.line;
      return node;
    }
    if (t.isKeyword('true') || t.isKeyword('false')) {
      this.next();
      const node: JsNode = new JsNode(JsNodeType.BOOLEAN);
      node.flag = t.text === 'true';
      return node;
    }
    if (t.isKeyword('null')) {
      this.next();
      return new JsNode(JsNodeType.NULL);
    }
    if (t.isKeyword('undefined')) {
      this.next();
      return new JsNode(JsNodeType.UNDEFINED);
    }
    if (t.isKeyword('function')) {
      return this.parseFunction(true);
    }
    if (t.isKeyword('new')) {
      this.next();
      // 注意：这里不能再用 parseCallOrMember —— 它会把 A() 的括号一起吃掉，
      // 生成 CALL(A) 而不是 NEW(A)，导致 new A() 变成「直接调用类」。
      let callee: JsNode = this.parsePrimary();
      // 允许 new a.b.C / new a[b].C 这类成员路径
      while (this.peek().isPunct('.') || this.peek().isPunct('[')) {
        const access: JsToken = this.next();
        const member: JsNode = new JsNode(access.isPunct('.') ? JsNodeType.MEMBER : JsNodeType.INDEX);
        member.line = access.line;
        member.children.push(callee);
        if (access.isPunct('.')) {
          const nameTok: JsToken = this.peek();
          if (nameTok.type !== JsTokenType.IDENT) {
            throw this.error('成员访问缺少属性名');
          }
          this.next();
          member.text = nameTok.text;
        } else {
          member.children.push(this.parseExpression());
          this.expect(']');
        }
        callee = member;
      }
      const node: JsNode = new JsNode(JsNodeType.NEW);
      node.line = t.line;
      node.children.push(callee);
      // 构造参数
      if (this.peek().isPunct('(')) {
        this.next();
        while (!this.peek().isPunct(')') && !this.atEnd()) {
          if (this.peek().isPunct('...')) {
            this.next();
            const spread: JsNode = new JsNode(JsNodeType.SPREAD);
            spread.children.push(this.parseAssign());
            node.children.push(spread);
          } else {
            node.children.push(this.parseAssign());
          }
          if (!this.accept(',')) {
            break;
          }
        }
        this.expect(')');
      }
      return node;
    }
    if (t.isPunct('(')) {
      this.next();
      const inner: JsNode = this.parseExpression();
      this.expect(')');
      return inner;
    }
    if (t.isPunct('[')) {
      return this.parseArrayLiteral();
    }
    if (t.isPunct('{')) {
      return this.parseObjectLiteral();
    }
    if (t.type === JsTokenType.IDENT) {
      this.next();
      const node: JsNode = new JsNode(JsNodeType.IDENT);
      node.text = t.text;
      node.line = t.line;
      return node;
    }
    if (t.isKeyword('this')) {
      this.next();
      const node: JsNode = new JsNode(JsNodeType.IDENT);
      node.text = 'this';
      node.line = t.line;
      return node;
    }
    throw this.error(`无法解析的记号「${t.text.length > 0 ? t.text : '结尾'}」`);
  }

  private parseArrayLiteral(): JsNode {
    this.expect('[');
    const node: JsNode = new JsNode(JsNodeType.ARRAY);
    while (!this.atEnd() && !this.peek().isPunct(']')) {
      if (this.peek().isPunct('...')) {
        this.next();
        const spread: JsNode = new JsNode(JsNodeType.SPREAD);
        spread.children.push(this.parseAssign());
        node.children.push(spread);
      } else {
        node.children.push(this.parseAssign());
      }
      if (!this.accept(',')) {
        break;
      }
    }
    this.expect(']');
    return node;
  }

  private parseObjectLiteral(): JsNode {
    this.expect('{');
    const node: JsNode = new JsNode(JsNodeType.OBJECT);
    while (!this.atEnd() && !this.peek().isPunct('}')) {
      // 展开：`{...base, a: 1}`。解释器的 OBJECT 求值早就支持 SPREAD 子节点，
      // 只是解析器原先不认 `...`，整条规则直接语法错（书源里合并对象常这么写）。
      if (this.peek().isPunct('...')) {
        this.next();
        const spread: JsNode = new JsNode(JsNodeType.SPREAD);
        spread.children.push(this.parseAssign());
        node.keys.push('');          // 占位，保证 keys 与 children 下标对齐
        node.children.push(spread);
        if (!this.accept(',')) {
          break;
        }
        continue;
      }
      const keyTok: JsToken = this.next();
      let key: string = keyTok.text;
      if (keyTok.type === JsTokenType.NUMBER) {
        key = `${keyTok.num}`;
      }
      if (this.accept(':')) {
        node.keys.push(key);
        node.children.push(this.parseAssign());
      } else if (this.peek().isPunct('(')) {
        // 方法简写：`{ open(url) { ... } }`（真源如 `const window = { open(url){...} }`）
        const fn: JsNode = new JsNode(JsNodeType.FUNCTION);
        fn.line = keyTok.line;
        fn.text = key;
        fn.flag = true;
        this.expect('(');
        while (!this.atEnd() && !this.peek().isPunct(')')) {
          const p: JsToken = this.next();
          if (p.type !== JsTokenType.IDENT) {
            throw this.error('函数参数必须是标识符');
          }
          fn.keys.push(p.text);
          if (!this.accept(',')) {
            break;
          }
        }
        this.expect(')');
        fn.children.push(this.parseBlock());
        node.keys.push(key);
        node.children.push(fn);
      } else {
        // 简写 {a}：值 = 同名标识符
        node.keys.push(key);
        const ref: JsNode = new JsNode(JsNodeType.IDENT);
        ref.text = key;
        node.children.push(ref);
      }
      if (!this.accept(',')) {
        break;
      }
    }
    this.expect('}');
    return node;
  }

  /** function 表达式 / 声明 */
  private parseFunction(anonymousAllowed: boolean): JsNode {
    const kw: JsToken = this.expect('function');
    const node: JsNode = new JsNode(JsNodeType.FUNCTION);
    node.line = kw.line;
    if (this.peek().type === JsTokenType.IDENT) {
      node.text = this.next().text;
    } else if (!anonymousAllowed) {
      throw this.error('函数声明缺少名字');
    }
    this.expect('(');
    while (!this.atEnd() && !this.peek().isPunct(')')) {
      const p: JsToken = this.next();
      if (p.type !== JsTokenType.IDENT) {
        throw this.error('函数参数必须是标识符');
      }
      node.keys.push(p.text);
      if (!this.accept(',')) {
        break;
      }
    }
    this.expect(')');
    node.flag = true; // 块体
    node.children.push(this.parseBlock());
    return node;
  }
}

function textNodeOf(text: string): JsNode {
  const node: JsNode = new JsNode(JsNodeType.STRING);
  node.text = text;
  return node;
}

/** 从解析出的程序里取出单个表达式（模板串 ${} 里的代码用） */
export function extractSingleExpression(program: JsNode, line: number): JsNode {
  const stmts: JsNode[] = program.children;
  if (stmts.length === 1 && stmts[0].type === JsNodeType.EXPR_STMT && stmts[0].children.length === 1) {
    return stmts[0].children[0];
  }
  // 多语句：包成函数体后立即调用（`${(()=>{...})()}` 的简化处理）
  const fn: JsNode = new JsNode(JsNodeType.FUNCTION);
  fn.flag = true;
  fn.line = line;
  fn.keys = [];
  const body: JsNode = new JsNode(JsNodeType.BLOCK);
  body.children = stmts;
  fn.children.push(body);
  const call: JsNode = new JsNode(JsNodeType.CALL);
  call.line = line;
  call.children.push(fn);
  return call;
}

/** 便捷入口：源码 → AST */
export function parseJs(source: string): JsNode {
  return JsParser.parse(source);
}
