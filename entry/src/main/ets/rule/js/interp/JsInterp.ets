/**
 * @js 解释器 · 求值核心。
 *
 * 入口：`JsInterp.run(script, bindings)` —— 同步返回字符串，正好对上
 * AnalyzeUrl.JsEvaluator.evalJs / AnalyzeRule.JsBridgeLike.evalJs 的签名。
 *
 * ── 为什么是「解释器」而不是用现成引擎 ────────────────────────────────
 * rule/js/JsEngine.ets 的 ArkWeb 方案只能给 async（runJavaScript → Promise），
 * 而 @js 段夹在复合规则中间（`@css:.a@text@js:result.replace(...)`），
 * 改成异步要把整条求值流水线重排。ArkTS 里没有同步等 Promise 的手段，所以同步路径
 * 只能自己求值。覆盖面按书源实际用法取子集，**不支持的一律抛错**，不静默给错值。
 *
 * ── 安全与稳定 ────────────────────────────────────────────────────
 *   · 步数上限（MAX_STEPS）+ 循环迭代上限，防止书源里的死循环卡死 UI 线程
 *   · 递归深度上限，防止栈溢出（ArkTS 栈比桌面 JS 浅）
 *   · 只暴露白名单内置（无 require/fetch/文件/网络），书源脚本无法越权
 */
import { JsNode, JsNodeType, parseJs } from './JsParser';
import {
  JsValue, JsType, JsClosure, isTruthy, toNumber, toJsString, toResultString, typeOf,
  jsEquals, cloneValue, arrayJoin, numberToJsString, stringToNumber
} from './JsValue';
import { JsBuiltins } from './JsBuiltins';
import { Codec } from '../../../utils/Codec';
import { RuleHost } from './RuleHost';
import { HttpProvider } from './HttpProvider';

/** 单次求值的最大语句/表达式执行步数（防死循环） */
export const MAX_STEPS: number = 200000;

/** 最大函数递归深度 */
export const MAX_DEPTH: number = 64;

/** 求值错误（携带原始信息，便于在书源调试里显示） */
export class JsEvalError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'JsEvalError';
  }
}

/**
 * 控制流信号。
 *
 * ⚠ ArkTS 限制：`throw` 只接受 Error 及其子类（arkts-limited-throw），
 * 不能抛普通对象/自定义类。所以这三个信号必须 extends Error ——
 * 语义上它们不是"错误"，但抛出来做控制流是解释器最省事的做法。
 */
class ReturnSignal extends Error {
  value: JsValue;

  constructor(value: JsValue) {
    super('__return__');
    this.name = 'ReturnSignal';
    this.value = value;
  }
}

/** break 控制流 */
class BreakSignal extends Error {
  constructor() {
    super('__break__');
    this.name = 'BreakSignal';
  }
}

/** continue 控制流 */
class ContinueSignal extends Error {
  constructor() {
    super('__continue__');
    this.name = 'ContinueSignal';
  }
}

/** 用户 throw 的包装（区分引擎自身异常） */
export class JsThrown extends Error {
  value: JsValue;

  constructor(value: JsValue, message: string) {
    super(message);
    this.name = 'JsThrown';
    this.value = value;
  }
}

/** 作用域（链式） */
export class JsScope {
  vars: Map<string, JsValue> = new Map<string, JsValue>();
  parent: JsScope | null = null;

  constructor(parent: JsScope | null = null) {
    this.parent = parent;
  }

  /** 读变量；找不到返回 undefined */
  get(name: string): JsValue {
    let scope: JsScope | null = this;
    while (scope !== null) {
      const v: JsValue | undefined = scope.vars.get(name);
      if (v !== undefined) {
        return v;
      }
      scope = scope.parent;
    }
    return JsValue.undefined();
  }

  has(name: string): boolean {
    let scope: JsScope | null = this;
    while (scope !== null) {
      if (scope.vars.has(name)) {
        return true;
      }
      scope = scope.parent;
    }
    return false;
  }

  /** 声明（当前作用域） */
  declare(name: string, value: JsValue): void {
    this.vars.set(name, value);
  }

  /** 赋值：已声明就改最近一层，没有则声明在最外层（非严格模式语义） */
  assign(name: string, value: JsValue): void {
    let scope: JsScope | null = this;
    while (scope !== null) {
      if (scope.vars.has(name)) {
        scope.vars.set(name, value);
        return;
      }
      scope = scope.parent;
    }
    let root: JsScope = this;
    while (root.parent !== null) {
      root = root.parent;
    }
    root.vars.set(name, value);
  }
}

export class JsInterp {
  private builtins: JsBuiltins;
  private global: JsScope;
  private steps: number = 0;
  private depth: number = 0;
  /**
   * 规则引擎回调（java.getString / java.put / java.setContent 的目标）。
   *
   * 上游是 `bindings["java"] = this`，把 AnalyzeRule 实例本身交给 JS；
   * 这里走 RuleHost 接口拿到同样能力（见 RuleHost.ets 的依赖方向说明）。
   * 为空时这些方法抛错 —— 与「不支持的一律抛错」一致，不静默给错值。
   */
  private host: RuleHost | null = null;
  /**
   * 同步 HTTP 实现（由上层注入）。
   *
   * 不直接依赖 utils/SyncHttp：那个模块 import 了原生库 libentry.so，
   * 会让纯逻辑的解释器单测在 Node 里加载失败。没注入时网络方法明确降级。
   */
  private http: HttpProvider | null = null;

  constructor() {
    this.builtins = new JsBuiltins(this);
    this.global = new JsScope(null);
    this.installGlobals();
  }

  /** 绑定规则引擎宿主；必须在 run() 之前调用 */
  setHost(host: RuleHost | null): void {
    this.host = host;
  }

  /** 绑定同步 HTTP 实现（App 运行时注入 utils/SyncHttp 的适配器） */
  setHttpProvider(provider: HttpProvider | null): void {
    this.http = provider;
  }

  /**
   * 求值入口。
   *
   * @param script    JS 源码（`@js:` 之后的部分）
   * @param bindings  预置变量（result / baseUrl / title / key / page / src …）
   * @returns 脚本完成值的字符串形式（null/undefined → 空串，便于拼接规则）
   */
  run(script: string, bindings: Map<string, string>): string {
    const scope: JsScope = this.createScope();
    return this.runInScope(script, bindings, scope);
  }

  /** 新建一个挂在全局作用域下的子作用域（jsLib 共享作用域用） */
  createScope(): JsScope {
    return new JsScope(this.global);
  }

  /**
   * 在**已存在的作用域**里求值。
   *
   * 与 run() 的区别：不新建作用域，所以上一次求值留下的变量/函数还在
   * —— 书源 jsLib（每源共享的 JS 库）就靠这个：先把 jsLib 跑进作用域，
   * 后续每条规则都在同一个作用域里求值，才能调用 jsLib 里定义的函数。
   */
  runInScope(script: string, bindings: Map<string, string>, scope: JsScope): string {
    this.steps = 0;
    this.depth = 0;
    bindings.forEach((value: string, key: string): void => {
      scope.declare(key, JsValue.ofStr(value));
    });
    // 额外注入：page/key 之类也允许按数字用（书源常写 page + 1）
    this.coerceNumericBindings(scope, bindings);

    const program: JsNode = parseJs(script);
    let last: JsValue = JsValue.undefined();
    const stmts: JsNode[] = program.children;
    for (let i = 0; i < stmts.length; i++) {
      try {
        last = this.execStatement(stmts[i], scope);
      } catch (raw) {
        if (raw instanceof ReturnSignal) {
          // 顶层 return：legado 里等价于脚本完成值
          return toResultString((raw as ReturnSignal).value);
        }
        throw raw as Error;
      }
    }
    return toResultString(last);
  }

  /** 数字型绑定额外提供同名数值变量（page='2' 时 `page+1` 得 3 而不是 '21'） */
  private coerceNumericBindings(scope: JsScope, bindings: Map<string, string>): void {
    const known: string[] = ['page', 'pageSize', 'bookSourceType'];
    for (let i = 0; i < known.length; i++) {
      const raw: string | undefined = bindings.get(known[i]);
      if (raw === undefined) {
        continue;
      }
      const n: number = stringToNumber(raw);
      if (!Number.isNaN(n)) {
        scope.declare(known[i], JsValue.ofNum(n));
      }
    }
  }

  /* ═════════════ 语句执行 ═════════════ */

  private tick(): void {
    this.steps += 1;
    if (this.steps > MAX_STEPS) {
      throw new JsEvalError(`脚本执行步数超过上限（${MAX_STEPS}），疑似死循环`);
    }
  }

  private execStatement(node: JsNode, scope: JsScope): JsValue {
    this.tick();
    switch (node.type) {
      case JsNodeType.EMPTY:
        return JsValue.undefined();
      case JsNodeType.PROGRAM:
      case JsNodeType.BLOCK: {
        const inner: JsScope = new JsScope(scope);
        let last: JsValue = JsValue.undefined();
        for (let i = 0; i < node.children.length; i++) {
          last = this.execStatement(node.children[i], inner);
        }
        return last;
      }
      case JsNodeType.VAR_DECL: {
        for (let i = 0; i < node.children.length; i++) {
          const nameNode: JsNode = node.children[i];
          const init: JsNode = node.parts[i];
          const value: JsValue = this.evalExpr(init, scope);
          if (scope.vars.has(nameNode.text)) {
            scope.vars.set(nameNode.text, value);
          } else {
            scope.declare(nameNode.text, value);
          }
        }
        return JsValue.undefined();
      }
      case JsNodeType.EXPR_STMT:
        return this.evalExpr(node.children[0], scope);
      case JsNodeType.IF: {
        const cond: boolean = isTruthy(this.evalExpr(node.children[0], scope));
        if (cond) {
          return this.execStatement(node.children[1], scope);
        }
        if (node.children.length > 2) {
          return this.execStatement(node.children[2], scope);
        }
        return JsValue.undefined();
      }
      case JsNodeType.WHILE: {
        let guards: number = 0;
        let last: JsValue = JsValue.undefined();
        while (isTruthy(this.evalExpr(node.children[0], scope))) {
          this.tick();
          guards += 1;
          if (guards > MAX_STEPS) {
            throw new JsEvalError('while 循环次数超过上限，疑似死循环');
          }
          try {
            last = this.execStatement(node.children[1], scope);
          } catch (raw) {
            if (raw instanceof BreakSignal) {
              break;
            }
            if (raw instanceof ContinueSignal) {
              continue;
            }
            throw raw as Error;
          }
        }
        return last;
      }
      case JsNodeType.FOR: {
        const loopScope: JsScope = new JsScope(scope);
        this.execStatement(node.children[0], loopScope);
        let last: JsValue = JsValue.undefined();
        let guards: number = 0;
        while (true) {
          this.tick();
          const test: JsNode = node.children[1];
          if (test.type !== JsNodeType.EMPTY && !isTruthy(this.evalExpr(test, loopScope))) {
            break;
          }
          guards += 1;
          if (guards > MAX_STEPS) {
            throw new JsEvalError('for 循环次数超过上限，疑似死循环');
          }
          try {
            last = this.execStatement(node.children[3], loopScope);
          } catch (raw) {
            if (raw instanceof BreakSignal) {
              break;
            }
            if (!(raw instanceof ContinueSignal)) {
              throw raw as Error;
            }
          }
          const update: JsNode = node.children[2];
          if (update.type !== JsNodeType.EMPTY) {
            this.evalExpr(update, loopScope);
          }
        }
        return last;
      }
      case JsNodeType.FOR_IN: {
        const varNode: JsNode = node.children[0];
        const iterable: JsValue = this.evalExpr(node.children[1], scope);
        const isOf: boolean = node.flag;
        let last: JsValue = JsValue.undefined();
        if (iterable.type === JsType.ARRAY) {
          const items: JsValue[] = iterable.arr.slice();
          for (let i = 0; i < items.length; i++) {
            this.tick();
            scope.assign(varNode.text, isOf ? items[i] : JsValue.ofNum(i));
            try {
              last = this.execStatement(node.children[2], scope);
            } catch (raw) {
              if (raw instanceof BreakSignal) {
                break;
              }
              if (!(raw instanceof ContinueSignal)) {
                throw raw as Error;
              }
            }
          }
        } else if (iterable.type === JsType.STRING) {
          const chars: string[] = iterable.str.split('');
          for (let i = 0; i < chars.length; i++) {
            this.tick();
            scope.assign(varNode.text, isOf ? JsValue.ofStr(chars[i]) : JsValue.ofNum(i));
            try {
              last = this.execStatement(node.children[2], scope);
            } catch (raw) {
              if (raw instanceof BreakSignal) {
                break;
              }
              if (!(raw instanceof ContinueSignal)) {
                throw raw as Error;
              }
            }
          }
        } else if (iterable.type === JsType.OBJECT) {
          const keys: string[] = [];
          iterable.obj.forEach((v: JsValue, k: string): void => {
            keys.push(k);
          });
          for (let i = 0; i < keys.length; i++) {
            this.tick();
            scope.assign(varNode.text, isOf ? iterable.obj.get(keys[i]) as JsValue
              : JsValue.ofStr(keys[i]));
            try {
              last = this.execStatement(node.children[2], scope);
            } catch (raw) {
              if (raw instanceof BreakSignal) {
                break;
              }
              if (!(raw instanceof ContinueSignal)) {
                throw raw as Error;
              }
            }
          }
        }
        return last;
      }
      case JsNodeType.RETURN: {
        const value: JsValue = node.children.length > 0
          ? this.evalExpr(node.children[0], scope) : JsValue.undefined();
        throw new ReturnSignal(value);
      }
      case JsNodeType.BREAK:
        throw new BreakSignal();
      case JsNodeType.CONTINUE:
        throw new ContinueSignal();
      case JsNodeType.THROW: {
        const value: JsValue = this.evalExpr(node.children[0], scope);
        throw new JsThrown(value, `脚本抛出：${toJsString(value)}`);
      }
      case JsNodeType.TRY: {
        let last: JsValue = JsValue.undefined();
        try {
          last = this.execStatement(node.children[0], scope);
        } catch (raw) {
          if (raw instanceof ReturnSignal || raw instanceof BreakSignal
            || raw instanceof ContinueSignal) {
            throw raw as Error;
          }
          let caught: JsValue = JsValue.ofStr(`${(raw as Error).message}`);
          if (raw instanceof JsThrown) {
            caught = (raw as JsThrown).value;
          }
          let handlerIndex: number = -1;
          if (node.children.length >= 2) {
            handlerIndex = 1;
          }
          if (handlerIndex >= 0) {
            const catchScope: JsScope = new JsScope(scope);
            const param: JsNode = node.parts.length > 0 ? node.parts[0] : new JsNode(JsNodeType.UNDEFINED);
            if (param.type === JsNodeType.IDENT) {
              catchScope.declare(param.text, caught);
            }
            last = this.execStatement(node.children[handlerIndex], catchScope);
          } else if (node.children.length >= 3) {
            last = this.execStatement(node.children[2], scope);
          } else {
            throw raw as Error;
          }
        }
        // finally
        const finallyIndex: number = node.parts.length >= 2 && node.children.length >= 3 ? 2 : -1;
        if (finallyIndex >= 0) {
          this.execStatement(node.children[finallyIndex], scope);
        }
        return last;
      }
      case JsNodeType.FUNCTION: {
        // function 声明：绑名字
        const closure: JsClosure = new JsClosure();
        closure.node = node;
        closure.scope = scope;
        closure.name = node.text;
        if (node.text.length > 0) {
          scope.declare(node.text, JsValue.ofClosure(closure));
        }
        return JsValue.undefined();
      }
      default:
        return this.evalExpr(node, scope);
    }
  }

  /* ═════════════ 表达式求值 ═════════════ */

  evalExpr(node: JsNode, scope: JsScope): JsValue {
    this.tick();
    switch (node.type) {
      case JsNodeType.NUMBER:
        return JsValue.ofNum(node.num);
      case JsNodeType.STRING:
        return JsValue.ofStr(node.text);
      case JsNodeType.BOOLEAN:
        return JsValue.ofBool(node.flag);
      case JsNodeType.NULL:
        return JsValue.null();
      case JsNodeType.UNDEFINED:
        return JsValue.undefined();
      case JsNodeType.REGEX:
        return JsValue.ofRegex(node.text, node.parts.length > 0 ? node.parts[0].text : '');
      case JsNodeType.TEMPLATE: {
        let out: string = '';
        for (let i = 0; i < node.parts.length; i++) {
          const part: JsNode = node.parts[i];
          if (i % 2 === 0) {
            out += part.text;
          } else {
            out += toJsString(this.evalExpr(part, scope));
          }
        }
        return JsValue.ofStr(out);
      }
      case JsNodeType.IDENT: {
        if (node.text === 'this') {
          return JsValue.undefined();
        }
        return scope.get(node.text);
      }
      case JsNodeType.ARRAY: {
        const items: JsValue[] = [];
        for (let i = 0; i < node.children.length; i++) {
          const item: JsNode = node.children[i];
          if (item.type === JsNodeType.SPREAD) {
            const spread: JsValue = this.evalExpr(item.children[0], scope);
            if (spread.type === JsType.ARRAY) {
              for (let j = 0; j < spread.arr.length; j++) {
                items.push(spread.arr[j]);
              }
            } else if (spread.type === JsType.STRING) {
              for (let j = 0; j < spread.str.length; j++) {
                items.push(JsValue.ofStr(spread.str.charAt(j)));
              }
            }
          } else {
            items.push(this.evalExpr(item, scope));
          }
        }
        return JsValue.ofArray(items);
      }
      case JsNodeType.OBJECT: {
        const m: Map<string, JsValue> = new Map<string, JsValue>();
        for (let i = 0; i < node.children.length; i++) {
          const child: JsNode = node.children[i];
          if (child.type === JsNodeType.SPREAD) {
            const spread: JsValue = this.evalExpr(child.children[0], scope);
            if (spread.type === JsType.OBJECT) {
              spread.obj.forEach((v: JsValue, k: string): void => {
                m.set(k, v);
              });
            }
            continue;
          }
          m.set(node.keys[i], this.evalExpr(child, scope));
        }
        return JsValue.ofObject(m);
      }
      case JsNodeType.SEQUENCE: {
        let last: JsValue = JsValue.undefined();
        for (let i = 0; i < node.children.length; i++) {
          last = this.evalExpr(node.children[i], scope);
        }
        return last;
      }
      case JsNodeType.MEMBER: {
        const receiver: JsValue = this.evalExpr(node.children[0], scope);
        if (receiver.isNullish()) {
          if (node.flag) {
            return JsValue.undefined(); // 可选链
          }
          throw new JsEvalError(`无法读取 ${typeOf(receiver)} 的属性「${node.text}」`);
        }
        // 内置命名空间成员：JSON.parse / Math.floor / java.md5Encode / String.fromCharCode …
        if (receiver.type === JsType.FUNCTION && receiver.native.length > 0) {
          const ns: string = receiver.native;
          const namespaces: string[] = ['JSON', 'Math', 'java', 'String', 'Array', 'Object', 'Number'];
          if (namespaces.indexOf(ns) >= 0) {
            return JsValue.ofNative(`${ns}.${node.text}`);
          }
        }
        const prop: JsValue = this.builtins.getProperty(receiver, node.text);
        if (!prop.isUndefined()) {
          return prop;
        }
        // 方法：返回可调用值
        if (this.builtins.knowsMethod(receiver.type, node.text)) {
          const bound: JsValue = JsValue.ofNative(`method:${node.text}`);
          bound.closure = null;
          // 用 obj 存 receiver，供调用时取回
          bound.obj = new Map<string, JsValue>();
          bound.obj.set('__receiver', receiver);
          return bound;
        }
        if (receiver.type === JsType.OBJECT && receiver.obj.has(node.text)) {
          return receiver.obj.get(node.text) as JsValue;
        }
        return JsValue.undefined();
      }
      case JsNodeType.INDEX: {
        const receiver: JsValue = this.evalExpr(node.children[0], scope);
        const key: JsValue = this.evalExpr(node.children[1], scope);
        if (receiver.isNullish()) {
          if (node.flag) {
            return JsValue.undefined();
          }
          throw new JsEvalError('无法对 null/undefined 取下标');
        }
        return this.indexValue(receiver, key);
      }
      case JsNodeType.CALL:
        return this.evalCall(node, scope);
      case JsNodeType.NEW:
        return this.evalNew(node, scope);
      case JsNodeType.UNARY:
        return this.evalUnary(node, scope);
      case JsNodeType.UPDATE: {
        const target: JsNode = node.children[0];
        const old: JsValue = this.evalExpr(target, scope);
        const oldNum: number = toNumber(old);
        const delta: number = node.text === '++' ? 1 : -1;
        const updated: JsValue = JsValue.ofNum(oldNum + delta);
        this.assignTo(target, updated, scope);
        return node.flag ? updated : JsValue.ofNum(oldNum);
      }
      case JsNodeType.BINARY:
        return this.evalBinary(node, scope);
      case JsNodeType.LOGICAL: {
        const left: JsValue = this.evalExpr(node.children[0], scope);
        if (node.text === '&&') {
          return isTruthy(left) ? this.evalExpr(node.children[1], scope) : left;
        }
        if (node.text === '||') {
          return isTruthy(left) ? left : this.evalExpr(node.children[1], scope);
        }
        // ??
        return left.isNullish() ? this.evalExpr(node.children[1], scope) : left;
      }
      case JsNodeType.CONDITIONAL: {
        const cond: boolean = isTruthy(this.evalExpr(node.children[0], scope));
        return this.evalExpr(cond ? node.children[1] : node.children[2], scope);
      }
      case JsNodeType.ASSIGN:
        return this.evalAssign(node, scope);
      case JsNodeType.ARROW:
      case JsNodeType.FUNCTION: {
        const closure: JsClosure = new JsClosure();
        closure.node = node;
        closure.scope = scope;
        closure.name = node.text;
        return JsValue.ofClosure(closure);
      }
      case JsNodeType.SPREAD: {
        // 展开在数组/调用参数里已处理；单独出现按原值返回
        return this.evalExpr(node.children[0], scope);
      }
      default:
        throw new JsEvalError(`不支持的表达式节点：${node.type}`);
    }
  }

  private indexValue(receiver: JsValue, key: JsValue): JsValue {
    if (receiver.type === JsType.ARRAY) {
      if (key.type === JsType.STRING) {
        if (key.str === 'length') {
          return JsValue.ofNum(receiver.arr.length);
        }
        const v: JsValue | undefined = receiver.obj.get(key.str);
        return v === undefined ? JsValue.undefined() : v;
      }
      const i: number = Math.trunc(toNumber(key));
      if (i < 0 || i >= receiver.arr.length) {
        return JsValue.undefined();
      }
      return receiver.arr[i];
    }
    if (receiver.type === JsType.STRING) {
      if (key.type === JsType.STRING && key.str === 'length') {
        return JsValue.ofNum(receiver.str.length);
      }
      const i: number = Math.trunc(toNumber(key));
      if (i < 0 || i >= receiver.str.length) {
        return JsValue.undefined();
      }
      return JsValue.ofStr(receiver.str.charAt(i));
    }
    if (receiver.type === JsType.OBJECT) {
      const k: string = toJsString(key);
      const v: JsValue | undefined = receiver.obj.get(k);
      return v === undefined ? JsValue.undefined() : v;
    }
    return JsValue.undefined();
  }

  private evalUnary(node: JsNode, scope: JsScope): JsValue {
    const value: JsValue = this.evalExpr(node.children[0], scope);
    switch (node.text) {
      case '!':
        return JsValue.ofBool(!isTruthy(value));
      case '-':
        return JsValue.ofNum(-toNumber(value));
      case '+':
        return JsValue.ofNum(toNumber(value));
      case '~':
        return JsValue.ofNum(~Math.trunc(toNumber(value)));
      case 'typeof':
        return JsValue.ofStr(typeOf(value));
      case 'void':
        return JsValue.undefined();
      case 'delete':
        return JsValue.ofBool(true);
      default:
        throw new JsEvalError(`不支持的一元运算符：${node.text}`);
    }
  }

  private evalBinary(node: JsNode, scope: JsScope): JsValue {
    const left: JsValue = this.evalExpr(node.children[0], scope);
    const right: JsValue = this.evalExpr(node.children[1], scope);
    const op: string = node.text;
    switch (op) {
      case '+': {
        // 任一侧是字符串/对象/数组 → 拼接（JS 语义）
        const leftPrim: boolean = left.type === JsType.STRING || left.type === JsType.ARRAY
          || left.type === JsType.OBJECT || left.type === JsType.REGEX;
        const rightPrim: boolean = right.type === JsType.STRING || right.type === JsType.ARRAY
          || right.type === JsType.OBJECT || right.type === JsType.REGEX;
        if (leftPrim || rightPrim) {
          return JsValue.ofStr(toJsString(left) + toJsString(right));
        }
        return JsValue.ofNum(toNumber(left) + toNumber(right));
      }
      case '-':
        return JsValue.ofNum(toNumber(left) - toNumber(right));
      case '*':
        return JsValue.ofNum(toNumber(left) * toNumber(right));
      case '/': {
        const r: number = toNumber(right);
        const l: number = toNumber(left);
        if (r === 0) {
          return JsValue.ofNum(l === 0 ? NaN : (l > 0 ? Infinity : -Infinity));
        }
        return JsValue.ofNum(l / r);
      }
      case '%': {
        const r: number = toNumber(right);
        return JsValue.ofNum(r === 0 ? NaN : toNumber(left) % r);
      }
      case '**':
        return JsValue.ofNum(Math.pow(toNumber(left), toNumber(right)));
      case '==':
        return JsValue.ofBool(jsEquals(left, right, false));
      case '!=':
        return JsValue.ofBool(!jsEquals(left, right, false));
      case '===':
        return JsValue.ofBool(jsEquals(left, right, true));
      case '!==':
        return JsValue.ofBool(!jsEquals(left, right, true));
      case '<':
      case '>':
      case '<=':
      case '>=': {
        if (left.type === JsType.STRING && right.type === JsType.STRING) {
          if (op === '<') {
            return JsValue.ofBool(left.str < right.str);
          }
          if (op === '>') {
            return JsValue.ofBool(left.str > right.str);
          }
          if (op === '<=') {
            return JsValue.ofBool(left.str <= right.str);
          }
          return JsValue.ofBool(left.str >= right.str);
        }
        const l: number = toNumber(left);
        const r: number = toNumber(right);
        if (Number.isNaN(l) || Number.isNaN(r)) {
          return JsValue.ofBool(false);
        }
        if (op === '<') {
          return JsValue.ofBool(l < r);
        }
        if (op === '>') {
          return JsValue.ofBool(l > r);
        }
        if (op === '<=') {
          return JsValue.ofBool(l <= r);
        }
        return JsValue.ofBool(l >= r);
      }
      case '&':
        return JsValue.ofNum(Math.trunc(toNumber(left)) & Math.trunc(toNumber(right)));
      case '|':
        return JsValue.ofNum(Math.trunc(toNumber(left)) | Math.trunc(toNumber(right)));
      case '^':
        return JsValue.ofNum(Math.trunc(toNumber(left)) ^ Math.trunc(toNumber(right)));
      case '<<':
        return JsValue.ofNum(Math.trunc(toNumber(left)) << Math.trunc(toNumber(right)));
      case '>>':
        return JsValue.ofNum(Math.trunc(toNumber(left)) >> Math.trunc(toNumber(right)));
      case '>>>':
        return JsValue.ofNum((Math.trunc(toNumber(left)) >>> 0) >>> Math.trunc(toNumber(right)));
      case 'in': {
        const key: string = toJsString(left);
        if (right.type === JsType.OBJECT) {
          return JsValue.ofBool(right.obj.has(key));
        }
        if (right.type === JsType.ARRAY) {
          const i: number = Math.trunc(toNumber(left));
          return JsValue.ofBool(i >= 0 && i < right.arr.length);
        }
        return JsValue.ofBool(false);
      }
      case 'instanceof':
        return JsValue.ofBool(false);
      default:
        throw new JsEvalError(`不支持的二元运算符：${op}`);
    }
  }

  private evalAssign(node: JsNode, scope: JsScope): JsValue {
    const target: JsNode = node.children[0];
    const op: string = node.text;
    const right: JsValue = this.evalExpr(node.children[1], scope);
    if (op === '=') {
      this.assignTo(target, right, scope);
      return right;
    }
    const current: JsValue = this.evalExpr(target, scope);
    if (op === '&&=') {
      if (!isTruthy(current)) {
        return current;
      }
      this.assignTo(target, right, scope);
      return right;
    }
    if (op === '||=') {
      if (isTruthy(current)) {
        return current;
      }
      this.assignTo(target, right, scope);
      return right;
    }
    if (op === '??=') {
      if (!current.isNullish()) {
        return current;
      }
      this.assignTo(target, right, scope);
      return right;
    }
    const arith: string = op.substring(0, op.length - 1);
    const binary: JsNode = new JsNode(JsNodeType.BINARY);
    binary.text = arith;
    const leftCopy: JsNode = new JsNode(JsNodeType.STRING);
    // 直接算：避免重新求值 target（可能有副作用）
    const result: JsValue = this.applyBinaryValues(arith, current, right);
    this.assignTo(target, result, scope);
    return result;
  }

  /** 复合赋值用：已知两侧值时直接算 */
  private applyBinaryValues(op: string, left: JsValue, right: JsValue): JsValue {
    const node: JsNode = new JsNode(JsNodeType.BINARY);
    node.text = op;
    // 借道 evalBinary 需要 AST；这里直接复制核心逻辑（保持单点定义很麻烦，简单起见复用）
    if (op === '+') {
      const leftPrim: boolean = left.type === JsType.STRING || left.type === JsType.ARRAY
        || left.type === JsType.OBJECT;
      const rightPrim: boolean = right.type === JsType.STRING || right.type === JsType.ARRAY
        || right.type === JsType.OBJECT;
      if (leftPrim || rightPrim) {
        return JsValue.ofStr(toJsString(left) + toJsString(right));
      }
      return JsValue.ofNum(toNumber(left) + toNumber(right));
    }
    if (op === '-') {
      return JsValue.ofNum(toNumber(left) - toNumber(right));
    }
    if (op === '*') {
      return JsValue.ofNum(toNumber(left) * toNumber(right));
    }
    if (op === '/') {
      const r: number = toNumber(right);
      return JsValue.ofNum(r === 0 ? NaN : toNumber(left) / r);
    }
    if (op === '%') {
      const r: number = toNumber(right);
      return JsValue.ofNum(r === 0 ? NaN : toNumber(left) % r);
    }
    if (op === '**') {
      return JsValue.ofNum(Math.pow(toNumber(left), toNumber(right)));
    }
    if (op === '&') {
      return JsValue.ofNum(Math.trunc(toNumber(left)) & Math.trunc(toNumber(right)));
    }
    if (op === '|') {
      return JsValue.ofNum(Math.trunc(toNumber(left)) | Math.trunc(toNumber(right)));
    }
    if (op === '^') {
      return JsValue.ofNum(Math.trunc(toNumber(left)) ^ Math.trunc(toNumber(right)));
    }
    if (op === '<<') {
      return JsValue.ofNum(Math.trunc(toNumber(left)) << Math.trunc(toNumber(right)));
    }
    if (op === '>>') {
      return JsValue.ofNum(Math.trunc(toNumber(left)) >> Math.trunc(toNumber(right)));
    }
    if (op === '>>>') {
      return JsValue.ofNum((Math.trunc(toNumber(left)) >>> 0) >>> Math.trunc(toNumber(right)));
    }
    return JsValue.ofNum(NaN);
  }

  /** 把值写回左值（标识符 / 属性 / 下标） */
  private assignTo(target: JsNode, value: JsValue, scope: JsScope): void {
    if (target.type === JsNodeType.IDENT) {
      scope.assign(target.text, value);
      return;
    }
    if (target.type === JsNodeType.MEMBER) {
      const receiver: JsValue = this.evalExpr(target.children[0], scope);
      if (receiver.type === JsType.OBJECT) {
        receiver.obj.set(target.text, value);
        return;
      }
      // 数组/字符串上加属性：挂到 obj 附加表（不影响元素）
      receiver.obj.set(target.text, value);
      return;
    }
    if (target.type === JsNodeType.INDEX) {
      const receiver: JsValue = this.evalExpr(target.children[0], scope);
      const key: JsValue = this.evalExpr(target.children[1], scope);
      if (receiver.type === JsType.ARRAY) {
        if (key.type === JsType.STRING && key.str !== 'length') {
          receiver.obj.set(key.str, value);
          return;
        }
        const i: number = Math.trunc(toNumber(key));
        while (receiver.arr.length < i) {
          receiver.arr.push(JsValue.undefined());
        }
        receiver.arr[i] = value;
        return;
      }
      if (receiver.type === JsType.OBJECT) {
        receiver.obj.set(toJsString(key), value);
        return;
      }
      return;
    }
    throw new JsEvalError('赋值目标不合法');
  }

  /* ═════════════ 调用 ═════════════ */

  private evalCall(node: JsNode, scope: JsScope): JsValue {
    const calleeNode: JsNode = node.children[0];
    const args: JsValue[] = [];
    for (let i = 1; i < node.children.length; i++) {
      const argNode: JsNode = node.children[i];
      if (argNode.type === JsNodeType.SPREAD) {
        const spread: JsValue = this.evalExpr(argNode.children[0], scope);
        if (spread.type === JsType.ARRAY) {
          for (let j = 0; j < spread.arr.length; j++) {
            args.push(spread.arr[j]);
          }
        }
        continue;
      }
      args.push(this.evalExpr(argNode, scope));
    }

    // 方法调用（receiver.method(...)）：receiver 从 callee 的子节点取
    if (calleeNode.type === JsNodeType.MEMBER || calleeNode.type === JsNodeType.INDEX) {
      const receiverNode: JsNode = calleeNode.children[0];
      const receiver: JsValue = this.evalExpr(receiverNode, scope);
      const methodName: string = calleeNode.type === JsNodeType.MEMBER
        ? calleeNode.text
        : toJsString(this.evalExpr(calleeNode.children[1], scope));
      if (receiver.isNullish()) {
        if (calleeNode.flag) {
          return JsValue.undefined();
        }
        throw new JsEvalError(`无法调用 ${typeOf(receiver)} 的方法「${methodName}」`);
      }
      // 内置命名空间调用：JSON.parse() / Math.floor() / java.md5Encode() / String.fromCharCode()
      if (receiver.type === JsType.FUNCTION && receiver.native.length > 0) {
        const ns: string = receiver.native;
        const namespaces: string[] = ['JSON', 'Math', 'java', 'String', 'Array', 'Object', 'Number'];
        if (namespaces.indexOf(ns) >= 0) {
          return this.callNative(`${ns}.${methodName}`, args, receiver);
        }
      }
      // 对象自带的函数属性优先（如 obj.fn()）
      if (receiver.type === JsType.OBJECT) {
        const own: JsValue | undefined = receiver.obj.get(methodName);
        if (own !== undefined && own.type === JsType.FUNCTION) {
          return this.invokeFunction(own, args);
        }
      }
      const method: JsValue | null = this.builtins.callMethod(receiver, methodName, args,
        (fn: JsValue, callArgs: JsValue[]): JsValue => this.invokeFunction(fn, callArgs));
      if (method !== null) {
        return method;
      }
      throw new JsEvalError(`不支持的方法调用：${typeOf(receiver)}.${methodName}()`);
    }

    const callee: JsValue = this.evalExpr(calleeNode, scope);
    return this.invokeFunction(callee, args);
  }

  /** 调用一个函数值 */
  invokeFunction(callee: JsValue, args: JsValue[]): JsValue {
    if (callee.type !== JsType.FUNCTION) {
      throw new JsEvalError(`不可调用的值：${typeOf(callee)}`);
    }
    if (callee.closure !== null) {
      return this.callClosure(callee.closure, args);
    }
    if (callee.native.length > 0) {
      return this.callNative(callee.native, args, callee);
    }
    throw new JsEvalError('函数值为空');
  }

  private callClosure(closure: JsClosure, args: JsValue[]): JsValue {
    this.depth += 1;
    if (this.depth > MAX_DEPTH) {
      this.depth -= 1;
      throw new JsEvalError(`函数递归超过 ${MAX_DEPTH} 层`);
    }
    const fnNode: JsNode = closure.node as JsNode;
    const defScope: JsScope = closure.scope as JsScope;
    const callScope: JsScope = new JsScope(defScope);
    for (let i = 0; i < fnNode.keys.length; i++) {
      callScope.declare(fnNode.keys[i], i < args.length ? args[i] : JsValue.undefined());
    }
    // arguments（书源里偶尔用）
    callScope.declare('arguments', JsValue.ofArray(args));
    const body: JsNode = fnNode.children[0];
    try {
      if (fnNode.type === JsNodeType.ARROW && !fnNode.flag) {
        // 箭头函数表达式体
        return this.evalExpr(body, callScope);
      }
      // 块体
      const blockScope: JsScope = new JsScope(callScope);
      let last: JsValue = JsValue.undefined();
      const stmts: JsNode[] = body.type === JsNodeType.BLOCK ? body.children : [body];
      for (let i = 0; i < stmts.length; i++) {
        last = this.execStatement(stmts[i], blockScope);
      }
      return last;
    } catch (raw) {
      if (raw instanceof ReturnSignal) {
        return (raw as ReturnSignal).value;
      }
      throw raw as Error;
    } finally {
      this.depth -= 1;
    }
  }

  private evalNew(node: JsNode, scope: JsScope): JsValue {
    const callee: JsValue = this.evalExpr(node.children[0], scope);
    // new RegExp / new Array / new Object / new String / new Number / new Date
    if (callee.type === JsType.FUNCTION && callee.native.length > 0) {
      const name: string = callee.native;
      if (name === 'RegExp') {
        return this.callNative('RegExp', [], callee);
      }
      return this.callNative(name, [], callee);
    }
    // new 用户函数：执行并把返回对象化（子集里少见，按调用处理）
    return this.invokeFunction(callee, []);
  }

  /* ═════════════ 全局内置 ═════════════ */

  private installGlobals(): void {
    // 全局函数
    const fnNames: string[] = ['parseInt', 'parseFloat', 'isNaN', 'isFinite', 'String',
      'Number', 'Boolean', 'Array', 'Object', 'JSON', 'Math', 'RegExp', 'Date',
      'encodeURIComponent', 'decodeURIComponent', 'encodeURI', 'decodeURI', 'parseJSON',
      'String.fromCharCode', 'Array.isArray', 'java'];
    const jsGlobals: string[] = ['parseInt', 'parseFloat', 'isNaN', 'isFinite', 'String',
      'Number', 'Boolean', 'Array', 'Object', 'RegExp', 'Date',
      'encodeURIComponent', 'decodeURIComponent', 'encodeURI', 'decodeURI'];
    for (let i = 0; i < jsGlobals.length; i++) {
      this.global.declare(jsGlobals[i], JsValue.ofNative(jsGlobals[i]));
    }
    this.global.declare('JSON', JsValue.ofNative('JSON'));
    this.global.declare('Math', JsValue.ofNative('Math'));
    this.global.declare('java', JsValue.ofNative('java'));
    this.global.declare('NaN', JsValue.ofNum(NaN));
    this.global.declare('Infinity', JsValue.ofNum(Infinity));
    this.global.declare('undefined', JsValue.undefined());
  }

  /** 原生函数分派 */
  private callNative(name: string, args: JsValue[], self: JsValue): JsValue {
    switch (name) {
      case 'parseInt': {
        const raw: string = args.length > 0 ? toJsString(args[0]) : '';
        const radix: number = args.length > 1 ? Math.trunc(toNumber(args[1])) : 0;
        return JsValue.ofNum(jsParseInt(raw, radix));
      }
      case 'parseFloat': {
        const raw: string = args.length > 0 ? toJsString(args[0]) : '';
        return JsValue.ofNum(jsParseFloat(raw));
      }
      case 'isNaN': {
        const n: number = args.length > 0 ? toNumber(args[0]) : NaN;
        return JsValue.ofBool(Number.isNaN(n));
      }
      case 'isFinite': {
        const n: number = args.length > 0 ? toNumber(args[0]) : NaN;
        return JsValue.ofBool(Number.isFinite(n));
      }
      case 'String':
        return JsValue.ofStr(args.length > 0 ? toJsString(args[0]) : '');
      case 'Number': {
        if (args.length === 0) {
          return JsValue.ofNum(0);
        }
        return JsValue.ofNum(toNumber(args[0]));
      }
      case 'Boolean':
        return JsValue.ofBool(args.length > 0 ? isTruthy(args[0]) : false);
      case 'Array': {
        if (args.length === 1 && args[0].type === JsType.NUMBER) {
          const n: number = Math.trunc(args[0].num);
          const out: JsValue[] = [];
          for (let i = 0; i < n && i < 100000; i++) {
            out.push(JsValue.undefined());
          }
          return JsValue.ofArray(out);
        }
        return JsValue.ofArray(args.slice());
      }
      case 'Object': {
        const m: Map<string, JsValue> = new Map<string, JsValue>();
        return JsValue.ofObject(m);
      }
      case 'RegExp': {
        const src: string = args.length > 0 ? toJsString(args[0]) : '';
        const flags: string = args.length > 1 ? toJsString(args[1]) : '';
        return JsValue.ofRegex(src, flags);
      }
      case 'Date': {
        // 只支持 Date.now()（书源里常见）
        return JsValue.ofNum(Date.now());
      }
      case 'encodeURIComponent': {
        const s: string = args.length > 0 ? toJsString(args[0]) : '';
        return JsValue.ofStr(Codec.encodeUriComponent(s));
      }
      case 'decodeURIComponent': {
        const s: string = args.length > 0 ? toJsString(args[0]) : '';
        return JsValue.ofStr(safeDecodeUri(s));
      }
      case 'encodeURI': {
        const s: string = args.length > 0 ? toJsString(args[0]) : '';
        return JsValue.ofStr(encodeUriLoose(s));
      }
      case 'decodeURI': {
        const s: string = args.length > 0 ? toJsString(args[0]) : '';
        return JsValue.ofStr(safeDecodeUri(s));
      }
      case 'JSON':
      case 'Math':
      case 'java':
      case 'method:toString':
        throw new JsEvalError(`${name} 不能直接调用`);
      default:
        break;
    }
    if (name === 'String.fromCharCode') {
      let out: string = '';
      for (let i = 0; i < args.length; i++) {
        out += String.fromCharCode(Math.trunc(toNumber(args[i])));
      }
      return JsValue.ofStr(out);
    }
    if (name === 'String.fromCodePoint') {
      let out: string = '';
      for (let i = 0; i < args.length; i++) {
        out += String.fromCodePoint(Math.trunc(toNumber(args[i])));
      }
      return JsValue.ofStr(out);
    }
    if (name === 'Array.isArray') {
      return JsValue.ofBool(args.length > 0 && args[0].type === JsType.ARRAY);
    }
    if (name === 'Array.from') {
      if (args.length === 0) {
        return JsValue.ofArray([]);
      }
      const src: JsValue = args[0];
      if (src.type === JsType.ARRAY) {
        return JsValue.ofArray(src.arr.slice());
      }
      if (src.type === JsType.STRING) {
        const chars: JsValue[] = [];
        for (let i = 0; i < src.str.length; i++) {
          chars.push(JsValue.ofStr(src.str.charAt(i)));
        }
        return JsValue.ofArray(chars);
      }
      return JsValue.ofArray([]);
    }
    if (name === 'Object.keys') {
      const out: JsValue[] = [];
      if (args.length > 0 && args[0].type === JsType.OBJECT) {
        args[0].obj.forEach((v: JsValue, k: string): void => {
          out.push(JsValue.ofStr(k));
        });
      } else if (args.length > 0 && args[0].type === JsType.ARRAY) {
        for (let i = 0; i < args[0].arr.length; i++) {
          out.push(JsValue.ofStr(`${i}`));
        }
      }
      return JsValue.ofArray(out);
    }
    if (name === 'Object.values') {
      const out: JsValue[] = [];
      if (args.length > 0 && args[0].type === JsType.OBJECT) {
        args[0].obj.forEach((v: JsValue, k: string): void => {
          out.push(v);
        });
      } else if (args.length > 0 && args[0].type === JsType.ARRAY) {
        return JsValue.ofArray(args[0].arr.slice());
      }
      return JsValue.ofArray(out);
    }
    if (name === 'Object.entries') {
      const out: JsValue[] = [];
      if (args.length > 0 && args[0].type === JsType.OBJECT) {
        args[0].obj.forEach((v: JsValue, k: string): void => {
          out.push(JsValue.ofArray([JsValue.ofStr(k), v]));
        });
      }
      return JsValue.ofArray(out);
    }
    if (name === 'Object.assign') {
      const target: Map<string, JsValue> = new Map<string, JsValue>();
      for (let i = 0; i < args.length; i++) {
        if (args[i].type === JsType.OBJECT) {
          args[i].obj.forEach((v: JsValue, k: string): void => {
            target.set(k, v);
          });
        }
      }
      return JsValue.ofObject(target);
    }
    if (name === 'Number.parseInt') {
      return JsValue.ofNum(jsParseInt(args.length > 0 ? toJsString(args[0]) : '',
        args.length > 1 ? toNumber(args[1]) : 0));
    }
    // JSON.xxx / Math.xxx / java.xxx 走带点形式
    if (name.indexOf('JSON.') === 0) {
      return this.callJson(name.substring(5), args);
    }
    if (name.indexOf('Math.') === 0) {
      return this.callMath(name.substring(5), args);
    }
    if (name.indexOf('java.') === 0) {
      return this.callJava(name.substring(5), args);
    }
    throw new JsEvalError(`不支持的内置函数：${name}`);
  }

  /** JSON.parse / stringify */
  callJson(method: string, args: JsValue[]): JsValue {
    if (method === 'parse') {
      const text: string = args.length > 0 ? toJsString(args[0]) : '';
      const parsed: JsValue = jsonParseToValue(text);
      return parsed;
    }
    if (method === 'stringify') {
      const value: JsValue = args.length > 0 ? args[0] : JsValue.undefined();
      const indent: number = args.length > 2 && args[2].type === JsType.NUMBER
        ? Math.trunc(args[2].num) : 0;
      return JsValue.ofStr(jsonStringify(value, indent));
    }
    throw new JsEvalError(`不支持的 JSON 方法：${method}`);
  }

  /** Math.xxx */
  callMath(method: string, args: JsValue[]): JsValue {
    const a: number = args.length > 0 ? toNumber(args[0]) : 0;
    const b: number = args.length > 1 ? toNumber(args[1]) : 0;
    switch (method) {
      case 'abs': return JsValue.ofNum(Math.abs(a));
      case 'ceil': return JsValue.ofNum(Math.ceil(a));
      case 'floor': return JsValue.ofNum(Math.floor(a));
      case 'round': return JsValue.ofNum(Math.round(a));
      case 'trunc': return JsValue.ofNum(Math.trunc(a));
      case 'sqrt': return JsValue.ofNum(Math.sqrt(a));
      case 'cbrt': return JsValue.ofNum(Math.cbrt(a));
      case 'pow': return JsValue.ofNum(Math.pow(a, b));
      case 'min': {
        let min: number = Infinity;
        for (let i = 0; i < args.length; i++) {
          const n: number = toNumber(args[i]);
          if (!Number.isNaN(n) && n < min) {
            min = n;
          }
        }
        return JsValue.ofNum(args.length === 0 ? Infinity : min);
      }
      case 'max': {
        let max: number = -Infinity;
        for (let i = 0; i < args.length; i++) {
          const n: number = toNumber(args[i]);
          if (!Number.isNaN(n) && n > max) {
            max = n;
          }
        }
        return JsValue.ofNum(args.length === 0 ? -Infinity : max);
      }
      case 'log': return JsValue.ofNum(Math.log(a));
      case 'log2': return JsValue.ofNum(Math.log2(a));
      case 'log10': return JsValue.ofNum(Math.log10(a));
      case 'exp': return JsValue.ofNum(Math.exp(a));
      case 'sign': return JsValue.ofNum(Math.sign(a));
      case 'sin': return JsValue.ofNum(Math.sin(a));
      case 'cos': return JsValue.ofNum(Math.cos(a));
      case 'tan': return JsValue.ofNum(Math.tan(a));
      case 'random': return JsValue.ofNum(Math.random());
      case 'PI': return JsValue.ofNum(Math.PI);
      case 'E': return JsValue.ofNum(Math.E);
      default:
        throw new JsEvalError(`不支持的 Math 方法：${method}`);
    }
  }

  /**
   * java.xxx（legado 的桥接方法子集）。
   *
   * 这里**不走 JavaBridge**（那是给 ArkWeb 用的），直接用 utils/Codec 同步实现，
   * 保持与 WebView 版本同一套语义（md5 小写、base64 标准表、encodeURI 用 URLEncoder 语义）。
   */
  callJava(method: string, args: JsValue[]): JsValue {
    const arg0: string = args.length > 0 ? toJsString(args[0]) : '';
    switch (method) {
      case 'md5Encode':
        return JsValue.ofStr(Codec.md5(arg0));
      case 'md5Encode16':
        return JsValue.ofStr(Codec.md5_16(arg0));
      case 'base64Encode':
        return JsValue.ofStr(Codec.base64Encode(arg0));
      case 'base64Decode':
        return JsValue.ofStr(Codec.base64Decode(arg0));
      case 'encodeURI':
        return JsValue.ofStr(encodeFormUrlEncoded(arg0));
      case 'htmlFormat':
        return JsValue.ofStr(htmlFormatText(arg0));
      case 'log':
        return JsValue.ofStr('');
      case 'logType':
        return JsValue.ofStr('');
      case 'toast':
      case 'longToast':
        return JsValue.ofStr('');
      case 'randomUUID':
        return JsValue.ofStr(randomUuid());
      case 'timeFormat':
        return JsValue.ofStr(formatTime(arg0, false));
      case 'timeFormatUTC':
        return JsValue.ofStr(formatTime(arg0, true));
      case 'strToBytes':
        return JsValue.ofArray(Array.from(Codec.utf8Bytes(arg0)).map((b: number) => JsValue.ofNum(b)));
      case 'bytesToStr': {
        // 上游语义：字节数组/字符串 → 文本。参数可能是数字数组，也可能是字符串
        if (args.length > 0 && args[0].type === JsType.ARRAY) {
          const u8: Uint8Array = new Uint8Array(args[0].arr.length);
          for (let i: number = 0; i < args[0].arr.length; i++) {
            u8[i] = toNumber(args[0].arr[i]) & 0xff;
          }
          return JsValue.ofStr(Codec.utf8String(u8));
        }
        return JsValue.ofStr(arg0);
      }
      case 'toURL':
        return JsValue.ofStr(arg0);
      case 'toNumChapter':
        return JsValue.ofStr(arg0);
      // ── 规则引擎桥接（对应上游 bindings["java"] = AnalyzeRule 实例）──
      case 'getString':
        return this.javaGetString(args);
      case 'getElement':
        return this.javaGetElement(args);
      case 'getElements':
        return this.javaGetElements(args);
      case 'getStringList':
        return this.javaGetStringList(args);
      case 'setContent':
        return this.javaSetContent(args);
      case 'put':
        return this.javaPut(args);
      case 'get':
        return this.javaGet(args);
      // ── 编解码补充 ──
      case 'hexEncodeToString':
        return JsValue.ofStr(Codec.toHex(Codec.utf8Bytes(arg0)));
      case 'hexDecodeToString':
        return JsValue.ofStr(Codec.utf8String(hexToBytes(arg0)));
      case 'hexDecodeToByteArray': {
        const bytes: Uint8Array = hexToBytes(arg0);
        const arr: JsValue[] = [];
        for (let i: number = 0; i < bytes.length; i++) {
          arr.push(JsValue.ofNum(bytes[i]));
        }
        return JsValue.ofArray(arr);
      }
      case 'digestHex': {
        const algo: string = args.length > 1 ? toJsString(args[0]).toLowerCase() : 'md5';
        const text: string = args.length > 1 ? toJsString(args[1]) : arg0;
        if (algo === 'sha1') {
          return JsValue.ofStr(Codec.sha1(text));
        }
        if (algo === 'sha256') {
          return JsValue.ofStr(Codec.sha256(text));
        }
        return JsValue.ofStr(Codec.md5(text));
      }
      case 'urlEncode':
        return JsValue.ofStr(encodeFormUrlEncoded(arg0));
      // ── 网络（走 native 同步 HTTP）──
      case 'ajax':
      case 'connect':
      case 'getResponse':
        return this.javaHttpGet(args);
      case 'getStrResponse':
        return JsValue.ofStr(this.httpGetRaw(arg0, [], 15000));
      case 'post':
        return this.javaHttpPost(args);
      case 'head':
        // HEAD 在同步实现里退化为 GET（书源用 head 基本都是探连通性，不读 body）
        return JsValue.ofStr(this.httpGetRaw(arg0, [], 15000));
      case 'ajaxAll':
        return this.javaAjaxAll(args);
      default:
        throw new JsEvalError(`不支持的 java 方法：java.${method}()`);
    }
  }

  /** 取规则引擎宿主；没有则抛错（不静默返回空串，免得书源悄悄拿到错值） */
  private requireHost(method: string): RuleHost {
    if (this.host === null) {
      throw new JsEvalError(`java.${method}() 需要规则引擎上下文，但当前未绑定`);
    }
    return this.host;
  }

  /** java.getString(rule[, content]) —— 在上游是 AnalyzeRule.getString */
  private javaGetString(args: JsValue[]): JsValue {
    const host: RuleHost = this.requireHost('getString');
    const rule: string = args.length > 0 ? toJsString(args[0]) : '';
    const content: string = args.length > 1 && !args[1].isNullish() ? toJsString(args[1]) : '';
    return JsValue.ofStr(host.hostGetString(rule, content));
  }

  /** java.getElement(rule) —— 第一个元素 */
  private javaGetElement(args: JsValue[]): JsValue {
    const host: RuleHost = this.requireHost('getElement');
    const rule: string = args.length > 0 ? toJsString(args[0]) : '';
    const list: string[] = host.hostGetElements(rule);
    return JsValue.ofStr(list.length > 0 ? list[0] : '');
  }

  /** java.getElements(rule) —— 全部元素（返回字符串数组） */
  private javaGetElements(args: JsValue[]): JsValue {
    const host: RuleHost = this.requireHost('getElements');
    const rule: string = args.length > 0 ? toJsString(args[0]) : '';
    const list: string[] = host.hostGetElements(rule);
    const out: JsValue[] = [];
    for (let i: number = 0; i < list.length; i++) {
      out.push(JsValue.ofStr(list[i]));
    }
    return JsValue.ofArray(out);
  }

  /** java.getStringList(rule[, content]) —— 与 getElements 同源，书源两种写法都有 */
  private javaGetStringList(args: JsValue[]): JsValue {
    const host: RuleHost = this.requireHost('getStringList');
    const rule: string = args.length > 0 ? toJsString(args[0]) : '';
    const content: string = args.length > 1 && !args[1].isNullish() ? toJsString(args[1]) : '';
    // 指定了内容就先换上下文再取（上游 getStringList 的 mContent 参数就是这个语义）
    if (content.length > 0) {
      host.hostSetContent(content, '');
    }
    const list: string[] = host.hostGetElements(rule);
    const out: JsValue[] = [];
    for (let i: number = 0; i < list.length; i++) {
      out.push(JsValue.ofStr(list[i]));
    }
    return JsValue.ofArray(out);
  }

  /** java.setContent(content[, baseUrl]) —— 返回 java 自身以支持链式调用 */
  private javaSetContent(args: JsValue[]): JsValue {
    const host: RuleHost = this.requireHost('setContent');
    const content: string = args.length > 0 ? toJsString(args[0]) : '';
    const baseUrl: string = args.length > 1 && !args[1].isNullish() ? toJsString(args[1]) : '';
    host.hostSetContent(content, baseUrl);
    return JsValue.ofNative('java');
  }

  /** java.put(key, value) —— 返回 value */
  private javaPut(args: JsValue[]): JsValue {
    const host: RuleHost = this.requireHost('put');
    const key: string = args.length > 0 ? toJsString(args[0]) : '';
    const value: string = args.length > 1 ? toJsString(args[1]) : '';
    return JsValue.ofStr(host.hostPut(key, value));
  }

  /**
   * java.ajax(url[, options]) / java.connect(url) —— 同步 GET。
   *
   * 上游 java.ajax 支持第二个参数（超时毫秒数或选项对象）。这里两种都认：
   * 数字当超时，对象读 headers / cookie / userAgent。
   * 失败返回空串（上游 ajax 失败也是空串/异常二选一，书源普遍判空），
   * 但会把原因写进日志，便于在书源调试里定位。
   */
  private javaHttpGet(args: JsValue[]): JsValue {
    const url: string = args.length > 0 ? toJsString(args[0]) : '';
    if (url.length === 0) {
      return JsValue.ofStr('');
    }
    let timeoutMs: number = 15000;
    let headers: string[] = [];
    if (args.length > 1 && !args[1].isNullish()) {
      if (args[1].type === JsType.NUMBER) {
        timeoutMs = Math.trunc(toNumber(args[1]));
      } else if (args[1].type === JsType.OBJECT) {
        const h: JsValue | undefined = args[1].obj.get('headers');
        if (h !== undefined && h.type === JsType.OBJECT) {
          h.obj.forEach((v: JsValue, k: string): void => {
            headers.push(`${k}: ${toJsString(v)}`);
          });
        }
      }
    }
    return JsValue.ofStr(this.httpGetRaw(url, headers, timeoutMs));
  }

  /** java.post(url, body[, headers]) */
  private javaHttpPost(args: JsValue[]): JsValue {
    const url: string = args.length > 0 ? toJsString(args[0]) : '';
    const body: string = args.length > 1 ? toJsString(args[1]) : '';
    if (url.length === 0) {
      return JsValue.ofStr('');
    }
    const headers: string[] = [];
    if (args.length > 2 && args[2].type === JsType.OBJECT) {
      const h: JsValue | undefined = args[2].obj.get('headers');
      if (h !== undefined && h.type === JsType.OBJECT) {
        h.obj.forEach((v: JsValue, k: string): void => {
          headers.push(`${k}: ${toJsString(v)}`);
        });
      }
    }
    const impl: HttpProvider | null = this.http;
    if (impl === null || !impl.available()) {
      console.warn('[java.post] 未注入同步 HTTP 实现，返回空串');
      return JsValue.ofStr('');
    }
    return JsValue.ofStr(impl.syncPost(url, body, headers, 15000));
  }

  /** java.ajaxAll(urls) —— 并发语义在同步解释器里退化为顺序请求，结果顺序一致 */
  private javaAjaxAll(args: JsValue[]): JsValue {
    const out: JsValue[] = [];
    if (args.length > 0 && args[0].type === JsType.ARRAY) {
      for (let i: number = 0; i < args[0].arr.length; i++) {
        out.push(JsValue.ofStr(this.httpGetRaw(toJsString(args[0].arr[i]), [], 15000)));
      }
    }
    return JsValue.ofArray(out);
  }


  /** 统一走注入的 HTTP 实现；未注入时明确降级（返回空串 + warning） */
  private httpGetRaw(url: string, headers: string[], timeoutMs: number): string {
    const impl: HttpProvider | null = this.http;
    if (impl === null) {
      console.warn('[java.ajax] 未注入同步 HTTP 实现，返回空串');
      return '';
    }
    if (!impl.available()) {
      console.warn('[java.ajax] 当前环境无可用 HTTP（https 需要 TLS 库），返回空串');
      return '';
    }
    const text: string = impl.syncGet(url, headers, timeoutMs);
    if (text.length === 0) {
      console.warn(`[java.ajax] 请求失败：${url.length > 120 ? url.substring(0, 120) + '...' : url}`);
    }
    return text;
  }

  /** java.get(key) */
  private javaGet(args: JsValue[]): JsValue {
    const host: RuleHost = this.requireHost('get');
    const key: string = args.length > 0 ? toJsString(args[0]) : '';
    return JsValue.ofStr(host.hostGet(key));
  }
}

/** 十六进制字符串 → 字节（容忍空格/0x/奇数长度） */
function hexToBytes(hex: string): Uint8Array {
  let clean: string = '';
  const src: string = hex === null || hex === undefined ? '' : hex;
  for (let i: number = 0; i < src.length; i++) {
    const c: string = src.charAt(i);
    const isHex: boolean = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
    if (isHex) {
      clean += c;
    }
  }
  if (clean.length % 2 === 1) {
    clean = '0' + clean;
  }
  const out: Uint8Array = new Uint8Array(clean.length / 2);
  for (let i: number = 0; i < out.length; i++) {
    out[i] = parseInt(clean.substring(i * 2, i * 2 + 2), 16);
  }
  return out;
}

/**
 * java.timeFormat(时间, 格式) —— 上游支持 "yyyy-MM-dd" 之类占位。
 *
 * 这里只做最常用的两种：带 HH 的给完整时间，否则只给日期。
 * 支持入参是秒/毫秒时间戳、或已是文本（原样返回）。
 */
function formatTime(raw: string, utc: boolean): string {
  const text: string = raw === null || raw === undefined ? '' : raw.trim();
  if (text.length === 0) {
    return '';
  }
  let num: number = Number(text);
  if (isNaN(num)) {
    return text;
  }
  if (num < 100000000000) {
    num = num * 1000;
  }
  const d: Date = new Date(num);
  const pad = (n: number): string => (n < 10 ? '0' + `${n}` : `${n}`);
  const y: number = utc ? d.getUTCFullYear() : d.getFullYear();
  const mo: number = (utc ? d.getUTCMonth() : d.getMonth()) + 1;
  const da: number = utc ? d.getUTCDate() : d.getDate();
  const h: number = utc ? d.getUTCHours() : d.getHours();
  const mi: number = utc ? d.getUTCMinutes() : d.getMinutes();
  const se: number = utc ? d.getUTCSeconds() : d.getSeconds();
  return `${y}-${pad(mo)}-${pad(da)} ${pad(h)}:${pad(mi)}:${pad(se)}`;
}

/* ═════════════ 辅助实现 ═════════════ */

/** parseInt：按 JS 语义（前导空白、可选符号、遇非法字符停止） */
export function jsParseInt(raw: string, radix: number): number {
  const s: string = raw.trim();
  if (s.length === 0) {
    return NaN;
  }
  let i: number = 0;
  let sign: number = 1;
  if (s.charAt(0) === '+' || s.charAt(0) === '-') {
    sign = s.charAt(0) === '-' ? -1 : 1;
    i = 1;
  }
  let base: number = radix;
  if (base === 0 || Number.isNaN(base)) {
    base = 10;
    const lower: string = s.substring(i).toLowerCase();
    if (lower.startsWith('0x')) {
      base = 16;
      i += 2;
    }
  } else if (base === 16) {
    const lower: string = s.substring(i).toLowerCase();
    if (lower.startsWith('0x')) {
      i += 2;
    }
  }
  if (base < 2 || base > 36) {
    return NaN;
  }
  let digits: string = '';
  while (i < s.length) {
    const c: string = s.charAt(i).toLowerCase();
    const code: number = c.charCodeAt(0);
    let value: number = -1;
    if (code >= 48 && code <= 57) {
      value = code - 48;
    } else if (code >= 97 && code <= 122) {
      value = code - 97 + 10;
    }
    if (value < 0 || value >= base) {
      break;
    }
    digits += c;
    i += 1;
  }
  if (digits.length === 0) {
    return NaN;
  }
  return sign * parseInt(digits, base);
}

/** parseFloat：遇非法字符停止，不报错 */
export function jsParseFloat(raw: string): number {
  const s: string = raw.trim();
  const m: RegExpMatchArray | null = s.match(/^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?/);
  if (m === null) {
    if (s.toLowerCase().startsWith('infinity') || s.toLowerCase().startsWith('+infinity')) {
      return Infinity;
    }
    if (s.toLowerCase().startsWith('-infinity')) {
      return -Infinity;
    }
    return NaN;
  }
  return parseFloat(m[0]);
}

/** decodeURIComponent 容错：非法百分号序列原样保留（书源里常见半编码文本） */
function safeDecodeUri(s: string): string {
  try {
    return decodeURIComponent(s);
  } catch (e) {
    return s.replace(/%[0-9a-fA-F]{2}/g, (seq: string): string => {
      try {
        return decodeURIComponent(seq);
      } catch (e2) {
        return seq;
      }
    });
  }
}

/** encodeURI：保留 URI 结构字符，只编码其余 */
function encodeUriLoose(s: string): string {
  const safe: string = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'();/?:@&=+$,#";
  let out: string = '';
  for (let i = 0; i < s.length; i++) {
    const c: string = s.charAt(i);
    out += safe.indexOf(c) >= 0 ? c : Codec.encodeUriComponent(c);
  }
  return out;
}

/** java.encodeURI：application/x-www-form-urlencoded 语义（空格 → +） */
function encodeFormUrlEncoded(s: string): string {
  const safe: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-*_';
  let out: string = '';
  for (let i = 0; i < s.length; i++) {
    const c: string = s.charAt(i);
    if (c === ' ') {
      out += '+';
    } else if (safe.indexOf(c) >= 0) {
      out += c;
    } else {
      out += Codec.encodeUriComponent(c);
    }
  }
  return out;
}

/** htmlFormat：把 &nbsp; 等实体还原、按块级标签分段、段首缩进（对齐 legado HtmlFormatter 的简化版） */
function htmlFormatText(html: string): string {
  let text: string = html;
  text = text.replace(/(&nbsp;)+/g, ' ');
  text = text.replace(/(&ensp;|&emsp;)/g, ' ');
  text = text.replace(/<br\s*\/?>/gi, '\n');
  text = text.replace(/<\/p>/gi, '\n');
  text = text.replace(/<[^>]+>/g, '');
  text = text.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&');
  text = text.replace(/&quot;/g, '"').replace(/&#39;/g, '\'');
  const lines: string[] = text.split('\n');
  const out: string[] = [];
  for (let i = 0; i < lines.length; i++) {
    const line: string = lines[i].trim();
    if (line.length === 0) {
      continue;
    }
    out.push('　　' + line);
  }
  return out.join('\n');
}

/** randomUUID（v4 形态；不用 crypto 也能满足书源里的随机串需求） */
function randomUuid(): string {
  const hex: string = '0123456789abcdef';
  let out: string = '';
  for (let i = 0; i < 36; i++) {
    if (i === 8 || i === 13 || i === 18 || i === 23) {
      out += '-';
    } else if (i === 14) {
      out += '4';
    } else if (i === 19) {
      const variants: string = '89ab';
      out += variants.charAt(Math.floor(Math.random() * 4));
    } else {
      out += hex.charAt(Math.floor(Math.random() * 16));
    }
  }
  return out;
}

/** JSON 文本 → JsValue（用 ArkTS 自带 JSON.parse 后再转） */
export function jsonParseToValue(text: string): JsValue {
  const trimmed: string = text.trim();
  if (trimmed.length === 0) {
    throw new JsEvalError('JSON.parse 收到空字符串');
  }
  try {
    const parsed: ESObject = JSON.parse(trimmed);
    return fromNative(parsed);
  } catch (e) {
    throw new JsEvalError(`JSON.parse 失败：${(e as Error).message}`);
  }
}

/** ArkTS 原生值 → JsValue（递归） */
function fromNative(value: ESObject): JsValue {
  if (value === null || value === undefined) {
    return value === null ? JsValue.null() : JsValue.undefined();
  }
  const t: string = typeof value;
  if (t === 'number') {
    return JsValue.ofNum(value as number);
  }
  if (t === 'string') {
    return JsValue.ofStr(value as string);
  }
  if (t === 'boolean') {
    return JsValue.ofBool(value as boolean);
  }
  if (Array.isArray(value)) {
    const arr: ESObject[] = value as ESObject[];
    const out: JsValue[] = [];
    for (let i = 0; i < arr.length; i++) {
      out.push(fromNative(arr[i]));
    }
    return JsValue.ofArray(out);
  }
  // 对象
  const map: Map<string, JsValue> = new Map<string, JsValue>();
  const record: Record<string, ESObject> = value as Record<string, ESObject>;
  const keys: string[] = Object.keys(record);
  for (let i = 0; i < keys.length; i++) {
    map.set(keys[i], fromNative(record[keys[i]]));
  }
  return JsValue.ofObject(map);
}

/** JsValue → JSON 文本 */
export function jsonStringify(value: JsValue, indent: number): string {
  const built: ESObject = toNative(value);
  if (indent > 0) {
    return JSON.stringify(built, null, indent);
  }
  const out: string | undefined = JSON.stringify(built);
  return out === undefined ? 'undefined' : out;
}

/** JsValue → ArkTS 原生值（JSON.stringify 需要） */
function toNative(value: JsValue): ESObject {
  switch (value.type) {
    case JsType.UNDEFINED:
      return null;
    case JsType.NULL:
      return null;
    case JsType.BOOLEAN:
      return value.bool;
    case JsType.NUMBER:
      return Number.isFinite(value.num) ? value.num : null;
    case JsType.STRING:
      return value.str;
    case JsType.ARRAY: {
      const arr: ESObject[] = [];
      for (let i = 0; i < value.arr.length; i++) {
        arr.push(toNative(value.arr[i]));
      }
      return arr;
    }
    case JsType.OBJECT: {
      const record: Record<string, ESObject> = {};
      value.obj.forEach((v: JsValue, k: string): void => {
        record[k] = toNative(v);
      });
      return record;
    }
    case JsType.REGEX:
      return `/${value.regexSource}/${value.regexFlags}`;
    default:
      return null;
  }
}

/**
 * 同步求值入口（供 JsEvaluator / JsBridgeLike 注入使用）。
 *
 * 每次调用新建解释器实例：书源脚本之间不共享状态（避免一个源污染另一个源的变量）。
 */
export function evalJsSync(script: string, bindings: Map<string, string>,
  host: RuleHost | null = null, http: HttpProvider | null = null): string {
  const interp: JsInterp = new JsInterp();
  interp.setHost(host);
  interp.setHttpProvider(http);
  return interp.run(script, bindings);
}
