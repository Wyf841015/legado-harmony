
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
import { PrefsSettingsStore } from '../../../utils/PrefsSettingsStore';
import { JsAsyncCache, JsAsyncOp, JsAsyncPendingError } from './JsAsyncOp';
import { JsFileApi } from '../JsFileApi';
import { ZipNative } from '../ZipNative';
import { safeCompile } from '../../SafeRegex';
import { Crypto } from '../../../utils/Crypto';
import { RuleHost } from './RuleHost';
import { HttpProvider } from './HttpProvider';
import { TtfDecoder, TtfDecodeMap, TtfParseResult } from '../../TtfDecoder';
import { s2t as cjkS2t, t2s as cjkT2s } from '../../../utils/CjkConvert';

/**
 * 同步 HTTP 超时（@js 里的 java.ajax / java.post 等）。
 *
 * 同步 HTTP 会阻塞主线程直到返回。旧的 15000ms 在病态源上（几百 item 每个都
 * java.ajax 同一个超时接口）会累计阻塞超过 6s，触发系统 THREAD_BLOCK_6S 杀进程。
 * 书源 ajax 大多是快速 API / 内网，4s 足够；超时快速失败让搜索继续。
 */
const SYNC_HTTP_TIMEOUT_MS: number = 4000;

/**
 * 单次求值（一次 run/runInScope）里允许的同步 HTTP **累计**耗时。
 *
 * 4s 是单次请求的上限，但一个源常连着发多个 `java.ajax`（分页 / 详情二次请求 /
 * 签名接口），逐个 4s 叠加仍会把主线程连续占住 6s 以上 —— 系统按
 * THREAD_BLOCK_6S 直接杀进程（真机 AppFreeze 堆栈就停在
 * `libentry.so(mbedtls_net_connect)`）。所以这里再封一层「本次求值总预算」，
 * 超了就快速失败返回空串，让这个源的字段降级，而不是让整个 App 崩。
 */
const SYNC_HTTP_EVAL_BUDGET_MS: number = 4000;

/**
 * ═══════════ 字体反爬句柄（java.queryTTF / java.replaceFont） ═══════════
 *
 * 上游把字体解析包成一个 Java 对象 QueryTTF，书源只做两件事：
 *     var f1 = java.queryTTF(b64);                       // 打乱字体（页面内嵌）
 *     var f2 = java.queryTTF("https://.../SourceHanSans.ttf");  // 基准字体
 *     result = java.replaceFont(result, f1, f2, true);   // 反查还原
 * 它没有任何公开方法（查过 QueryTTF.java：全是字段 + 解析），只当 handle 传回去。
 *
 * 所以这里不需要给解释器新增"宿主对象"类型：handle 就是普通 JsValue 对象，
 * 只带一个 __ttf 键指向登记表里的解析结果。
 *
 * **取值限制（与 FontAntiCrawler 现状一致）**：同步求值里只能解析
 * 内嵌 base64 / data:URI 的字体 —— 远端地址要在 JS 里同步取二进制，
 * 而 java.ajax 走的 SyncHttp 只回 UTF-8 文本（二进制会损坏）。
 * 远端字体取不到时返回 null（上游解析失败同样返回 null），
 * 书源里 `if (f1 && f2)` 的写法会自然跳过，不会把错值当成功。
 */
const TTF_DECODERS: Map<string, TtfDecoder> = new Map<string, TtfDecoder>();
const TTF_HANDLE_BY_SPEC: Map<string, string> = new Map<string, string>();
const TTF_MAPS: Map<string, TtfDecodeMap> = new Map<string, TtfDecodeMap>();
/** 同时保留的字体句柄上限：书源一条规则最多两三个，超了按最旧淘汰 */
const TTF_HANDLE_CAP: number = 8;

let ttfHandleSeq: number = 0;

/** 从 spec 里取出 base64：支持 `data:font/ttf;base64,xxxx` 与裸 base64；其余返回空 */
function extractFontBase64(spec: string): string {
  const text: string = spec.trim();
  if (text.length === 0) {
    return '';
  }
  const cut: number = text.indexOf('base64,');
  if (cut >= 0) {
    return text.substring(cut + 'base64,'.length).trim();
  }
  // 远端地址 / 本地路径：同步路径取不到字节，明确不认（不要错当 base64 去解）
  const lower: string = text.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://') || lower.indexOf('://') > 0 ||
    lower.startsWith('/') || lower.startsWith('file:')) {
    return '';
  }
  // 裸 base64 粗略校验：只允许 base64 字符集
  if (!/^[A-Za-z0-9+/=\s]+$/.test(text)) {
    return '';
  }
  return text.replace(/\s+/g, '');
}

/**
 * 字体 spec → 缓存键。
 *
 * 不用 Crypto.digestHex：那玩意依赖 native 加密库，在 Node 单测里不可用；
 * 早先的回退方案 `len`+长度会**撞键**（两个长度相同的字体 URL 会命中同一份缓存，
 * 实测把"取不到字体"错判成"取到了"）。
 * FNV-1a 32 位纯算术实现，字体串（base64 几百 KB / URL 几十字节）足够用，
 * 再拼上长度进一步降低碰撞概率。
 */
function ttfSpecKey(spec: string): string {
  let hash: number = 0x811c9dc5;
  for (let i = 0; i < spec.length; i++) {
    hash ^= spec.charCodeAt(i) & 0xff;
    hash = Math.imul(hash, 0x01000193) >>> 0;
  }
  return `${spec.length}:${hash.toString(16)}`;
}

/** 造一个字体 handle（JsValue 对象，只带 __ttf 键） */
function makeTtfHandle(key: string): JsValue {
  const obj: Map<string, JsValue> = new Map<string, JsValue>();
  obj.set('__ttf', JsValue.ofStr(key));
  return JsValue.ofObject(obj);
}

/** 从 handle 里取登记键；不是 handle 就返回空串 */
function ttfKeyOf(value: JsValue | null): string {
  if (value === null || value.type !== JsType.OBJECT) {
    return '';
  }
  const slot: JsValue | undefined = value.obj.get('__ttf');
  if (slot === undefined || slot.type !== JsType.STRING) {
    return '';
  }
  return slot.str;
}


/** 单次求值的最大语句/表达式执行步数（防死循环） */
export const MAX_STEPS: number = 200000;

/**
 * 「重计算源」放宽后的上限。
 *
 * 有些书源的 jsLib 是纯 JS 实现的加密算法（番茄签名的 MD5+SM3+AES+XXTEA），
 * 实测一条搜索要 ~2000 万步、1.9s（Node/V8）。默认 20 万步会把它们判成死循环，
 * 报「步数超过上限」——源直接不可用。
 *
 * 所以做成设置项：默认仍用 MAX_STEPS，用户显式打开「允许重计算书源」后才放大。
 * 放大后死循环保护变弱，代价是卡住的时间上限从 ~20 万步变成 2000 万步，
 * 所以必须由用户主动开启，不默认开。
 */
export const MAX_STEPS_HEAVY: number = 20000000;

/** 当前生效的步数上限（设置页切换「重计算书源」时改它） */
let gStepLimit: number = MAX_STEPS;

export function setStepLimit(limit: number): void {
  gStepLimit = limit > 0 ? limit : MAX_STEPS;
}

export function currentStepLimit(): number {
  return gStepLimit;
}

/** 按开关状态取上限：heavy 为真走放宽值 */
export function stepLimitFor(heavy: boolean): number {
  return heavy ? MAX_STEPS_HEAVY : MAX_STEPS;
}

/** 最大函数递归深度 */
export const MAX_DEPTH: number = 64;

/**
 * source / book / chapter 上「可以被调用」的方法名（4083 个真实书源实测出现过的）。
 *
 * 为什么需要这张表：这三个对象平时由 `setJsObjects` 注入成 JSON 快照，方法调用走
 * `callObjectBinding`；但**没注入**时（某条链路漏调、或单测环境）属性读取不能直接抛错 ——
 * 真实书源里 `typeof source.getVariable`、`if (book.map)` 很常见，抛错会让整段 @js 失败。
 * 有了这张表就能只对「确实是方法」的属性给 native 标记，数据字段（book.name）仍返回 undefined，
 * 不会被误当成函数（那会让 `if (book.name)` 恒真，比抛错更难查）。
 */
const HOST_OBJECT_METHODS: string[] = [
  'getKey', 'getTag', 'get', 'getVariable', 'getString', 'put', 'putVariable', 'setVariable',
  'getLoginHeaderMap', 'getLoginInfoMap', 'getLoginHeader', 'getLoginInfo',
  'putLoginHeader', 'putLoginInfo', 'putConcurrent',
  'getJava', 'isLocal', 'setReverseToc', 'setUseReplaceRule', 'putCustomVariable',
  'refreshExplore', 'refreshTocUrl', 'refreshBookInfo',
  // 布尔字段的「方法形式」：真实书源里有 `chapter.isVip()` 这种写法（3 个源），
  // 快照里 isVip 是字段，这里两种读法都接受
  'isVip', 'isPay', 'isVolume',
];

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
  /** 本次求值的开始时间（同步 HTTP 预算起点，见 SYNC_HTTP_EVAL_BUDGET_MS） */
  private httpEvalStartedAt: number = 0;
  /** 预算耗尽只提示一次，避免每个 item 都同步落盘一条日志 */
  private httpBudgetWarned: boolean = false;
  /**
   * 规则引擎回调（java.getString / java.put / java.setContent 的目标）。
   *
   * 上游是 `bindings["java"] = this`，把 AnalyzeRule 实例本身交给 JS；
   * 这里走 RuleHost 接口拿到同样能力（见 RuleHost.ets 的依赖方向说明）。
   * 为空时这些方法抛错 —— 与「不支持的一律抛错」一致，不静默给错值。
   */
  private host: RuleHost | null = null;
  /** 书源级共享变量（host 不可用时的 put/get 兜底，也是跨实例唯一的通路） */
  private sharedVars: Map<string, string> | null = null;
  /**
   * 同步 HTTP 实现（由上层注入）。
   *
   * 不直接依赖 utils/SyncHttp：那个模块 import 了原生库 libentry.so，
   * 会让纯逻辑的解释器单测在 Node 里加载失败。没注入时网络方法明确降级。
   */
  private http: HttpProvider | null = null;
  /** 当前脚本顶层作用域（java.getSource / getTag 读 source 绑定用） */
  private scriptScope: JsScope | null = null;
  /** class 声明注册表：类名 → CLASS 节点（实例化与方法调用都从这里取 AST） */
  private classes: Map<string, JsNode> = new Map<string, JsNode>();

  constructor() {
    this.builtins = new JsBuiltins(this);
    this.global = new JsScope(null);
    this.installGlobals();
  }

  /** 绑定规则引擎宿主；必须在 run() 之前调用 */
  setHost(host: RuleHost | null): void {
    this.host = host;
  }

  /**
   * 注入书源级共享变量表（searchUrl 段 put、bookList 段 get 靠它互通）。
   *
   * 没有 host 时 java.put/java.get 也能工作 —— 否则像长佩文学这类
   * 「searchUrl 里 put、bookList 里 get」的源，bookList 的 JS 会因
   * java.get 抛错整段失败，列表直接变 0 条。
   */
  setSharedVars(vars: Map<string, string> | null): void {
    this.sharedVars = vars;
  }

  /** 绑定同步 HTTP 实现（App 运行时注入 utils/SyncHttp 的适配器） */
  setHttpProvider(provider: HttpProvider | null): void {
    this.http = provider;
  }

  /**
   * 重放缓存（异步解释器用）：非 null 表示当前处于"重放模式"。
   *
   * · `java.webView` 这类必须等异步的调用：命中缓存直接用，未命中则抛
   *   `JsAsyncPendingError` 交给驱动层去真正执行（见 JsAsyncOp 的说明）；
   * · `ajax/get/post`：重放模式下也走缓存，避免"重放 N 次 = 请求 N 次"。
   */
  private asyncCache: JsAsyncCache | null = null;

  /** 设置重放缓存（null = 退出重放模式） */
  setAsyncCache(cache: JsAsyncCache | null): void {
    this.asyncCache = cache;
  }

  /**
   * 求值入口。
   *
   * @param script    JS 源码（`@js:` 之后的部分）
   * @param bindings  预置变量（result / baseUrl / title / key / page / src …）
   * @returns 脚本完成值的字符串形式（null/undefined → 空串，便于拼接规则）
   */
  run(script: string, bindings: Map<string, string>, structured: boolean = false): string {
    const scope: JsScope = this.createScope();
    return this.runInScope(script, bindings, scope, structured);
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
  runInScope(script: string, bindings: Map<string, string>, scope: JsScope,
    structured: boolean = false): string {
    this.steps = 0;
    this.depth = 0;
    // 本次求值的同步 HTTP 预算起点：httpGetRaw 按已耗时收敛超时并拒绝超额请求
    this.httpEvalStartedAt = Date.now();
    this.httpBudgetWarned = false;
    // java.getSource() / getTag() 要读 source 绑定；bindings 是声明在**脚本作用域**里
    // 而不是 global 上，所以这里留一个引用（null = 当前没有脚本在跑）
    this.scriptScope = scope;
    bindings.forEach((value: string, key: string): void => {
      // source / book / chapter 这类是对象绑定（书源里直接写 source.bookSourceName、
      // book.kind、chapter.title），不能当字符串塞进去。上游是把 Kotlin 对象直接
      // 挂到 Rhino 作用域，这里用 JSON 承载、在声明时还原成对象。
      // 其余 key 一律保持字符串语义（result 必须保持字符串 —— 书源常写 JSON.parse(result)）。
      if (OBJECT_BINDING_KEYS.indexOf(key) >= 0 && isJsonObjectText(value)) {
        try {
          const obj: JsValue = fromNative(JSON.parse(value) as ESObject);
          if (obj.type === JsType.OBJECT) {
            // 上游 source/book/chapter 都是 Java 对象，书源会直接调它们的方法
            // （`book.getVariable(k)`、`source.getLoginHeaderMap()` 均实测出现）。
            // 这里把同名方法挂成 native 函数，按前缀路由到 callObjectBinding。
            // **跳过已存在的键**：book/isVip 这类数据字段必须保持原值，
            // 被函数覆盖会让 `if (chapter.isVip)` 恒真。
            for (let i: number = 0; i < HOST_OBJECT_METHODS.length; i++) {
              const m: string = HOST_OBJECT_METHODS[i];
              if (!obj.obj.has(m)) {
                obj.obj.set(m, JsValue.ofNative(key + '.' + m));
              }
            }
          }
          scope.declare(key, obj);
          return;
        } catch (e) {
          // 解析失败就退回字符串
        }
      }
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
    return structured ? toStructuredString(last) : toResultString(last);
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
    if (this.steps > gStepLimit) {
      throw new JsEvalError(`脚本执行步数超过上限（${gStepLimit}），疑似死循环`);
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
      case JsNodeType.CLASS: {
        // 只登记声明，真正实例化在 new 时做
        this.classes.set(node.text, node);
        const ctor: JsValue = JsValue.ofNative(`@class|${node.text}`);
        if (scope.vars.has(node.text)) {
          scope.vars.set(node.text, ctor);
        } else {
          scope.declare(node.text, ctor);
        }
        return JsValue.undefined();
      }
      case JsNodeType.VAR_DECL: {
        for (let i = 0; i < node.children.length; i++) {
          const nameNode: JsNode = node.children[i];
          const init: JsNode = node.parts[i];
          const value: JsValue = this.evalExpr(init, scope);
          if (nameNode.type === JsNodeType.DESTRUCT) {
            // const {a, b: c} = obj / const [x, y] = arr
            this.bindDestruct(nameNode, value, scope);
            continue;
          }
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
      case JsNodeType.DO_WHILE: {
        // 与 while 的唯一区别：先执行一次循环体再判条件
        let guards: number = 0;
        let last: JsValue = JsValue.undefined();
        while (true) {
          this.tick();
          try {
            last = this.execStatement(node.children[0], scope);
          } catch (e) {
            if (e instanceof BreakSignal) {
              break;
            }
            if (e instanceof ContinueSignal) {
              // 继续到条件判断
            } else {
              throw e as Error;
            }
          }
          if (!isTruthy(this.evalExpr(node.children[1], scope))) {
            break;
          }
          guards += 1;
          if (guards > gStepLimit) {
            throw new JsEvalError('do-while 循环次数超过上限，疑似死循环');
          }
        }
        return last;
      }
      case JsNodeType.SWITCH: {
        // children[0] 是判别式，其余是各分支 BLOCK；parts 存 case 值；num 是 default 下标
        const subject: JsValue = this.evalExpr(node.children[0], scope);
        const defaultIndex: number = node.num;
        let startIndex: number = -1;
        for (let i = 1; i < node.children.length; i++) {
          const caseValue: JsValue = this.evalExpr(node.parts[i], scope);
          // switch 用严格相等（===），与 ES 语义一致
          if (jsEquals(subject, caseValue, true)) {
            startIndex = i;
            break;
          }
        }
        if (startIndex < 0) {
          if (defaultIndex < 0) {
            return JsValue.undefined();
          }
          startIndex = defaultIndex;
        }
        // 从命中的分支往后执行，遇 break 停止（实现 fallthrough 语义）
        let last: JsValue = JsValue.undefined();
        for (let i = startIndex; i < node.children.length; i++) {
          const block: JsNode = node.children[i];
          for (let j = 0; j < block.children.length; j++) {
            try {
              last = this.execStatement(block.children[j], scope);
            } catch (e) {
              if (e instanceof BreakSignal) {
                return last;
              }
              if (e instanceof ContinueSignal) {
                break;
              }
              throw e as Error;
            }
          }
        }
        return last;
      }
      case JsNodeType.WHILE: {
        let guards: number = 0;
        let last: JsValue = JsValue.undefined();
        while (isTruthy(this.evalExpr(node.children[0], scope))) {
          this.tick();
          guards += 1;
          if (guards > gStepLimit) {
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
          if (guards > gStepLimit) {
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
        /**
         * try/catch/finally。子句由解析器写在 node.text 里（'c' / 'f' / 'cf'）。
         *
         * 两个必须做对的点：
         *   ① 只有 finally 没有 catch 时，finally 块也要执行 —— 旧实现靠 parts.length
         *      猜，这种情况会把 finally 当 catch 跳过（实测 `try{a}finally{b}` 里 b 不跑）；
         *   ② return / break / continue 是控制流信号（异常实现），穿过 finally 时
         *      必须先把 finally 跑完再抛回去，否则 `try{ return 1 } finally { cleanup() }`
         *      的清理逻辑永远不执行。
         */
        const hasCatch: boolean = node.text.indexOf('c') >= 0;
        const hasFinally: boolean = node.text.indexOf('f') >= 0;
        const catchIndex: number = hasCatch ? 1 : -1;
        const finallyIndex: number = hasFinally ? (hasCatch ? 2 : 1) : -1;

        let last: JsValue = JsValue.undefined();
        let pending: Error | null = null;
        try {
          last = this.execStatement(node.children[0], scope);
        } catch (rawThrown) {
          const raw: Error = rawThrown as Error;
          const isControl: boolean = raw instanceof ReturnSignal || raw instanceof BreakSignal
            || raw instanceof ContinueSignal;
          if (isControl) {
            pending = raw;                       // 控制流：等 finally 跑完再抛回去
          } else if (hasCatch) {
            let caught: JsValue = JsValue.ofStr(`${raw.message}`);
            if (raw instanceof JsThrown) {
              caught = (raw as JsThrown).value;
            }
            const catchScope: JsScope = new JsScope(scope);
            const param: JsNode = node.parts.length > 0 ? node.parts[0] : new JsNode(JsNodeType.UNDEFINED);
            if (param.type === JsNodeType.IDENT) {
              catchScope.declare(param.text, caught);
            }
            try {
              last = this.execStatement(node.children[catchIndex], catchScope);
            } catch (rawInCatch) {
              pending = rawInCatch as Error;
            }
          } else {
            pending = raw;
          }
        }
        if (finallyIndex >= 0) {
          // finally 里抛错会覆盖前面的结果（与 JS 语义一致）
          this.execStatement(node.children[finallyIndex], scope);
        }
        if (pending !== null) {
          throw pending;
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
        // this 从作用域取：函数调用/class 实例方法会在自己的 fnScope 里 declare('this', ...)。
        // 此前这里硬编码返回 undefined，导致 class 方法里 this.x 永远读不到。
        if (node.text === 'this') {
          // 必须沿作用域链找：BLOCK 会新开一层作用域，this 声明在外层
          return scope.get('this');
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
            } else if (spread.type === JsType.OBJECT) {
              // `[...new Set(arr)]` / `[...map.keys()]`：展开集合对象
              const inner: JsValue | undefined = spread.obj.get('__items');
              if (inner !== undefined && inner.type === JsType.ARRAY) {
                for (let j = 0; j < inner.arr.length; j++) {
                  items.push(inner.arr[j]);
                }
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
          // source / book / chapter 未注入时（某条链路漏调 setJsObjects、或单测环境），
          // 属性**读取**不能直接抛错：真实书源里 `typeof source.getVariable`、
          // `if (book.map)` 这类读法很常见，抛错会让整段 @js 失败。
          // 已知方法给 native 标记（typeof = 'function'，真调用时走 callObjectBinding，
          // 未实现的方法返回空串）；其余成员一律给 undefined，
          // 与上游「取不到就是空」一致。
          const recvNode: JsNode = node.children[0];
          if (recvNode.type === JsNodeType.IDENT) {
            const ident: string = recvNode.text;
            if (ident === 'source' || ident === 'book' || ident === 'chapter') {
              if (HOST_OBJECT_METHODS.indexOf(node.text) >= 0) {
                // 已知方法：给 native 标记，typeof = 'function'，真调用时走 callObjectBinding
                return JsValue.ofNative(`${ident}.${node.text}`);
              }
              // 未知成员（`if (book.map)` 这类"读一下看看"的写法）：按 undefined。
              // 注意原来只有「已知方法」才兜底，其余仍会抛「无法读取 undefined 的属性」
              // —— 与上面注释承诺的「不抛错」相反，这类源会整段 @js 失败。
              return JsValue.undefined();
            }
          }
          if (node.flag) {
            return JsValue.undefined(); // 可选链
          }
          throw new JsEvalError(`无法读取 ${typeOf(receiver)} 的属性「${node.text}」`);
        }
        // 内置命名空间成员：JSON.parse / Math.floor / java.md5Encode / String.fromCharCode …
        if (receiver.type === JsType.FUNCTION && receiver.native.length > 0) {
          const ns: string = receiver.native;
          const namespaces: string[] = ['JSON', 'Math', 'java', 'cookie', 'cache',
            'String', 'Array', 'Object', 'Number', 'Date'];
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
      case 'delete': {
        // 原来是 `return ofBool(true)` 占位 —— 键根本没删掉，属于「静默错」。
        // 支持 delete obj.key / delete obj["key"] / delete arr[i]
        const target: JsNode = node.children[0];
        // 注意 AST 形状：`.a` 是 MEMBER（children=[对象]，属性名在 text），
        // `[i]` 是 INDEX（children=[对象, 下标]）。只按 children.length 判会漏掉 MEMBER。
        const isMember: boolean = target.type === JsNodeType.MEMBER && target.children.length === 1;
        const isIndex: boolean = target.type === JsNodeType.INDEX && target.children.length === 2;
        if (isMember || isIndex) {
          const base: JsValue = this.evalExpr(target.children[0], scope);
          const key: string = isMember ? target.text : toJsString(this.evalExpr(target.children[1], scope));
          if (base.type === JsType.OBJECT) {
            return JsValue.ofBool(base.obj.delete(key));
          }
          if (base.type === JsType.ARRAY) {
            const idx: number = Number(key);
            if (Number.isInteger(idx) && idx >= 0 && idx < base.arr.length) {
              // 数组 delete 语义是留洞（长度不变、该项变 undefined），跟 JS 一致
              base.arr[idx] = JsValue.undefined();
              return JsValue.ofBool(true);
            }
            return JsValue.ofBool(false);
          }
        }
        return JsValue.ofBool(true);
      }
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
      case 'instanceof': {
        // 原来是 `return ofBool(false)` 占位 —— `[] instanceof Array` 直接给 false，
        // 属于「静默错」：不报错，但依赖它的规则会悄悄跑偏。
        // 解释器没有真正的原型链，按右侧构造器名 + 左边值的类型判，够书源用。
        const rhs: JsNode = node.children[1];
        const ctor: string = rhs.type === JsNodeType.IDENT ? rhs.text : toJsString(right);
        switch (ctor) {
          case 'Array':
            return JsValue.ofBool(left.type === JsType.ARRAY);
          case 'Object':
            // JS 里数组/函数也是 Object 的实例
            return JsValue.ofBool(left.type === JsType.OBJECT || left.type === JsType.ARRAY
              || left.type === JsType.FUNCTION || left.type === JsType.REGEX);
          case 'String':
            return JsValue.ofBool(left.type === JsType.STRING);
          case 'Number':
            return JsValue.ofBool(left.type === JsType.NUMBER);
          case 'Boolean':
            return JsValue.ofBool(left.type === JsType.BOOLEAN);
          case 'Function':
            return JsValue.ofBool(left.type === JsType.FUNCTION);
          case 'RegExp':
            return JsValue.ofBool(left.type === JsType.REGEX);
          case 'Error':
            return JsValue.ofBool(left.type === JsType.OBJECT
              && left.obj.has('message') && left.obj.has('stack') === false ? true
                : left.type === JsType.OBJECT && left.obj.has('message'));
          case 'Date':
            // 本解释器的 Date 是带 __ms 的普通对象
            return JsValue.ofBool(left.type === JsType.OBJECT && left.obj.has('__ms'));
          case 'Map':
            return JsValue.ofBool(left.type === JsType.OBJECT
              && left.obj.has('__kind') && toJsString(left.obj.get('__kind') as JsValue) === 'map');
          case 'Set':
            return JsValue.ofBool(left.type === JsType.OBJECT
              && left.obj.has('__kind') && toJsString(left.obj.get('__kind') as JsValue) === 'set');
          default:
            return JsValue.ofBool(false);
        }
      }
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
        } else if (spread.type === JsType.OBJECT) {
          // `[...new Set(arr)]` / `[...map.keys()]`：展开集合类对象
          const inner: JsValue | undefined = spread.obj.get('__items');
          if (inner !== undefined && inner.type === JsType.ARRAY) {
            for (let j = 0; j < inner.arr.length; j++) {
              args.push(inner.arr[j]);
            }
          }
        }
        continue;
      }
      args.push(this.evalExpr(argNode, scope));
    }

    // 方法调用（receiver.method(...)）：receiver 从 callee 的子节点取
    if (calleeNode.type === JsNodeType.MEMBER || calleeNode.type === JsNodeType.INDEX) {
      const receiverNode: JsNode = calleeNode.children[0];
      // source.xxx() / book.xxx() / chapter.xxx()：这些方法只依赖共享变量表与宿主，
      // 不依赖对象快照本身。所以即使调用方没注入 setJsObjects（单测、或某条链路漏了注入），
      // 方法调用也必须可用 —— 否则 `book.putVariable(...)` 会变成
      // 「无法调用 undefined 的方法」，整段 @js 直接失败。
      if (receiverNode.type === JsNodeType.IDENT && calleeNode.type === JsNodeType.MEMBER) {
        const ident: string = receiverNode.text;
        if (ident === 'source' || ident === 'book' || ident === 'chapter') {
          // 先看脚本作用域里这个标识符绑定的对象**自己有没有**这个方法。
          //
          // 书源里 `var book = JSON.parse(result); book.getX()` 这种用 book /
          // chapter / source 当局部变量名的写法，方法必须落在那个对象上。
          // 以前这里无条件拦截、一律走宿主分派表，未列名的方法静默返回空串
          // —— 表现为「有响应但字段全空」，比直接报错难排查得多。
          //
          // 注入的只读 JSON 快照没有函数成员（见 JsObjects 的能力边界注释），
          // 所以不会被误判成 shadow；`source.getKey()` 这类仍然走下面的宿主分派兜底。
          const bound: JsValue = scope.get(ident);
          let ownFunction: boolean = false;
          if (bound.type === JsType.OBJECT) {
            const own: JsValue | undefined = bound.obj.get(calleeNode.text);
            ownFunction = own !== undefined && own.type === JsType.FUNCTION;
          }
          if (!ownFunction) {
            return this.callObjectBinding(ident, calleeNode.text, args);
          }
        }
      }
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
        // java.createSymmetricCrypto(...) 返回的句柄：参数编码在 native 串里，
        // 形如 "@crypto|<transformation>|<key>|<iv>"，方法名在这里分派。
        if (ns.startsWith('@crypto|')) {
          return this.callCryptoHandle(ns, methodName, args);
        }
        if (ns.startsWith('@asym|')) {
          return this.callAsymHandle(ns, methodName, args);
        }
        if (ns.startsWith('@sign|')) {
          return this.callSignHandle(ns, methodName, args);
        }
        const namespaces: string[] = ['JSON', 'Math', 'java', 'cookie', 'cache',
          'String', 'Array', 'Object', 'Number', 'Date'];
        if (ns === 'cookie') {
          return this.callCookieObject(methodName, args);
        }
        if (ns === 'cache') {
          return this.callCacheObject(methodName, args);
        }
        if (namespaces.indexOf(ns) >= 0) {
          return this.callNative(`${ns}.${methodName}`, args, receiver);
        }
      }
      // 对象自带的函数属性优先（如 obj.fn()）
      if (receiver.type === JsType.OBJECT) {
        const own: JsValue | undefined = receiver.obj.get(methodName);
        if (own !== undefined && own.type === JsType.FUNCTION) {
          // class 实例方法：@method|类名|方法名，执行时把 receiver 绑成 this
          if (own.native.startsWith('@method|')) {
            return this.callInstanceMethod(own.native, receiver, args, scope);
          }
          // 对象字面量方法 / 挂到对象上的 function：把 receiver 绑成 this
          return this.invokeFunction(own, args, receiver);
        }
      }
      const method: JsValue | null = this.builtins.callMethod(receiver, methodName, args,
        (fn: JsValue, callArgs: JsValue[], thisArg?: JsValue): JsValue =>
          this.invokeFunction(fn, callArgs, thisArg));
      if (method !== null) {
        return method;
      }
      throw new JsEvalError(`不支持的方法调用：${typeOf(receiver)}.${methodName}()`);
    }

    const callee: JsValue = this.evalExpr(calleeNode, scope);
    return this.invokeFunction(callee, args);
  }

  /**
   * 实例化一个 class。
   *
   * 语义按 ES 近似实现：
   *   ① 建空对象；② 把方法挂成实例属性（这样 obj.m() 能拿到，不需要 prototype 链）；
   *   ③ 以该对象为 this 执行 constructor。constructor 显式 return 对象时用它（少见）。
   */
  private instantiateClass(name: string, args: JsValue[], scope: JsScope): JsValue {
    const cls: JsNode | undefined = this.classes.get(name);
    const instance: JsValue = JsValue.ofObject(new Map<string, JsValue>());
    if (cls === undefined) {
      return instance;
    }
    // 挂方法
    for (let i = 0; i < cls.keys.length; i++) {
      instance.obj.set(cls.keys[i], JsValue.ofNative(`@method|${name}|${cls.keys[i]}`));
    }
    // 执行 constructor
    const ctorBody: JsNode = cls.children[0];
    if (ctorBody !== undefined && ctorBody.children.length > 0) {
      const fnScope: JsScope = new JsScope(scope);
      fnScope.declare('this', instance);
      // 形参名存在 CLASS 节点的 keys 之前没用上，这里用程序节点的 children 承载
      const params: JsNode[] = cls.parts.length > 0 ? cls.parts : [];
      for (let i = 0; i < params.length; i++) {
        fnScope.declare(params[i].text, i < args.length ? args[i] : JsValue.undefined());
      }
      fnScope.declare('arguments', JsValue.ofArray(args));
      for (let i = 0; i < ctorBody.children.length; i++) {
        this.execStatement(ctorBody.children[i], fnScope);
      }
    }
    return instance;
  }

  /** 调用实例方法：以 receiver 为 this 执行类里登记的方法体 */
  private callInstanceMethod(handle: string, receiver: JsValue, args: JsValue[], scope: JsScope): JsValue {
    const parts: string[] = handle.split('|');
    const className: string = parts.length > 1 ? parts[1] : '';
    const methodName: string = parts.length > 2 ? parts[2] : '';
    const cls: JsNode | undefined = this.classes.get(className);
    if (cls === undefined) {
      throw new JsEvalError(`未定义的类：${className}`);
    }
    let body: JsNode | null = null;
    for (let i = 0; i < cls.keys.length; i++) {
      if (cls.keys[i] === methodName) {
        body = cls.children[i + 1];
        break;
      }
    }
    if (body === null) {
      throw new JsEvalError(`类 ${className} 没有方法 ${methodName}`);
    }
    const fnScope: JsScope = new JsScope(scope);
    fnScope.declare('this', receiver);
    let last: JsValue = JsValue.undefined();
    for (let i = 0; i < body.children.length; i++) {
      try {
        last = this.execStatement(body.children[i], fnScope);
      } catch (e) {
        if (e instanceof ReturnSignal) {
          return e.value;
        }
        throw e as Error;
      }
    }
    return last;
  }

  /**
   * 把解构模式绑到实际值上。
   *
   * pattern.text 为 '[' 走数组解构（keys 是下标），'{' 走对象解构（keys 是属性名）。
   * 支持嵌套（children 里再是 DESTRUCT）与默认值（parts 同下标非 UNDEFINED 时生效）。
   */
  private bindDestruct(pattern: JsNode, value: JsValue, scope: JsScope): void {
    const isArrayPattern: boolean = pattern.text === '[';
    for (let i = 0; i < pattern.children.length; i++) {
      const target: JsNode = pattern.children[i];
      const key: string = pattern.keys[i];
      let field: JsValue = JsValue.undefined();
      if (isArrayPattern) {
        const idx: number = parseInt(key, 10);
        if (value.type === JsType.ARRAY && idx >= 0 && idx < value.arr.length) {
          field = value.arr[idx];
        } else if (value.type === JsType.STRING && idx >= 0 && idx < value.str.length) {
          field = JsValue.ofStr(value.str.charAt(idx));
        }
      } else {
        if (value.type === JsType.OBJECT && key.length > 0) {
          const got: JsValue | undefined = value.obj.get(key);
          if (got !== undefined) {
            field = got;
          }
        } else if (value.type === JsType.ARRAY && key.length > 0) {
          // 对象解构用在数组上（书源偶尔这么写），按索引兜底
          const idx: number = parseInt(key, 10);
          if (!isNaN(idx) && idx >= 0 && idx < value.arr.length) {
            field = value.arr[idx];
          }
        }
      }
      // 默认值：只有取不到（null/undefined）时才求值，与 ES 语义一致
      if (field.isNullish() && pattern.parts[i].type !== JsNodeType.UNDEFINED) {
        field = this.evalExpr(pattern.parts[i], scope);
      }
      if (target.type === JsNodeType.DESTRUCT) {
        this.bindDestruct(target, field, scope);
        continue;
      }
      if (scope.vars.has(target.text)) {
        scope.vars.set(target.text, field);
      } else {
        scope.declare(target.text, field);
      }
    }
  }

  /** 调用一个函数值（thisArg 由对象方法调用 / call / apply / bind 传入） */
  invokeFunction(callee: JsValue, args: JsValue[], thisArg?: JsValue): JsValue {
    if (callee.type !== JsType.FUNCTION) {
      throw new JsEvalError(`不可调用的值：${typeOf(callee)}`);
    }
    if (callee.boundFn !== null) {
      const merged: JsValue[] = callee.boundArgs.concat(args);
      return this.invokeFunction(callee.boundFn, merged, callee.boundThis === null ? thisArg : callee.boundThis);
    }
    if (callee.closure !== null) {
      return this.callClosure(callee.closure, args, thisArg);
    }
    if (callee.native.length > 0) {
      return this.callNative(callee.native, args, callee);
    }
    throw new JsEvalError('函数值为空');
  }

  private callClosure(closure: JsClosure, args: JsValue[], thisArg?: JsValue): JsValue {
    this.depth += 1;
    if (this.depth > MAX_DEPTH) {
      this.depth -= 1;
      throw new JsEvalError(`函数递归超过 ${MAX_DEPTH} 层`);
    }
    const fnNode: JsNode = closure.node as JsNode;
    const defScope: JsScope = closure.scope as JsScope;
    const callScope: JsScope = new JsScope(defScope);
    // 箭头函数沿用定义时的 this；普通函数把调用者传入的 thisArg 绑定到本层作用域
    if (fnNode.type !== JsNodeType.ARROW) {
      callScope.declare('this', thisArg === undefined ? JsValue.undefined() : thisArg);
    }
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
    // class 实例化必须排在 native 内置之前判断：@class|A 也是个 native 函值
    if (callee.type === JsType.FUNCTION && callee.native.startsWith('@class|')) {
      const ctorArgs: JsValue[] = [];
      for (let i = 1; i < node.children.length; i++) {
        ctorArgs.push(this.evalExpr(node.children[i], scope));
      }
      return this.instantiateClass(callee.native.substring(7), ctorArgs, scope);
    }
    // new RegExp / new Array / new Object / new String / new Number / new Date / new Error
    if (callee.type === JsType.FUNCTION && callee.native.length > 0) {
      const name: string = callee.native;
      const builtinArgs: JsValue[] = [];
      for (let i = 1; i < node.children.length; i++) {
        builtinArgs.push(this.evalExpr(node.children[i], scope));
      }
      // 原先这里一律传空数组，导致 `new Date(ts)` / `new Error("msg")` 的实参全丢
      return this.callNative(name, builtinArgs, callee);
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
      'Error', 'TypeError', 'RangeError', 'Set', 'Map',
      'encodeURIComponent', 'decodeURIComponent', 'encodeURI', 'decodeURI'];
    for (let i = 0; i < jsGlobals.length; i++) {
      this.global.declare(jsGlobals[i], JsValue.ofNative(jsGlobals[i]));
    }
    this.global.declare('JSON', JsValue.ofNative('JSON'));
    this.global.declare('Math', JsValue.ofNative('Math'));
    this.global.declare('java', JsValue.ofNative('java'));
    // 宿主对象：上游把 cookie / cache 作为全局对象暴露给脚本
    // （`{{cookie.getKey("https://qidian.com","_csrfToken")}}` 1580 处、`cache.get(...)` 122 处）。
    // 书源自己 `var cache = ...` 时会正常 shadow 掉（作用域优先）。
    this.global.declare('cookie', JsValue.ofNative('cookie'));
    this.global.declare('cache', JsValue.ofNative('cache'));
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
        // 无参 → 当前时间；单参 → 毫秒或可解析的时间串（书源里 `new Date(ts)` 常见）
        let ms: number = Date.now();
        if (args.length > 0) {
          if (args[0].type === JsType.NUMBER) {
            ms = args[0].num;
          } else {
            const parsed: number = Date.parse(toJsString(args[0]));
            ms = Number.isNaN(parsed) ? NaN : parsed;
          }
        }
        // 返回实例对象（带 __ms），方法在 JsBuiltins.callDate 里分派；
        // 这样 `new Date().getTime()` 这类写法才有意义（原先只返回数字）
        const inst: Map<string, JsValue> = new Map<string, JsValue>();
        inst.set('__ms', JsValue.ofNum(ms));
        // 标记这是 Date 实例：toNumber / toJsString 据此还原 JS 的
        // `+new Date()`（毫秒时间戳）与 `String(new Date())`（日期串）语义。
        // 书源里 `Math.round(new Date())` 生成签名时间戳极常见，缺了它恒为 NaN。
        inst.set('__isDate', JsValue.ofBool(true));
        return JsValue.ofObject(inst);
      }
      case 'Date.now': {
        return JsValue.ofNum(Date.now());
      }
      case 'Date.parse': {
        if (args.length === 0) {
          return JsValue.ofNum(NaN);
        }
        return JsValue.ofNum(Date.parse(toJsString(args[0])));
      }
      case 'Date.UTC': {
        // Date.UTC(year, month[, day[, hours[, minutes[, seconds[, ms]]]]])
        const y: number = args.length > 0 ? toNumber(args[0]) : 1970;
        const m: number = args.length > 1 ? toNumber(args[1]) : 0;
        const d: number = args.length > 2 ? toNumber(args[2]) : 1;
        const h: number = args.length > 3 ? toNumber(args[3]) : 0;
        const mi: number = args.length > 4 ? toNumber(args[4]) : 0;
        const s: number = args.length > 5 ? toNumber(args[5]) : 0;
        const ms: number = args.length > 6 ? toNumber(args[6]) : 0;
        const year: number = y >= 0 && y < 100 ? 1900 + y : y;
        return JsValue.ofNum(Date.UTC(year, m, d, h, mi, s, ms));
      }
      case 'Set': {
        // 用普通对象承载（不引新的 JsType）：__kind 标识类型、__items 存元素、size 随改随更
        const items: JsValue[] = [];
        if (args.length > 0) {
          const src: JsValue = args[0];
          if (src.type === JsType.ARRAY) {
            for (let i = 0; i < src.arr.length; i++) {
              JsInterp.setAdd(items, src.arr[i]);
            }
          } else if (src.type === JsType.OBJECT && src.obj.get('__kind') !== undefined) {
            const inner: JsValue | undefined = src.obj.get('__items');
            if (inner !== undefined && inner.type === JsType.ARRAY) {
              for (let i = 0; i < inner.arr.length; i++) {
                JsInterp.setAdd(items, inner.arr[i]);
              }
            }
          }
        }
        const setObj: Map<string, JsValue> = new Map<string, JsValue>();
        setObj.set('__kind', JsValue.ofStr('set'));
        setObj.set('__items', JsValue.ofArray(items));
        setObj.set('size', JsValue.ofNum(items.length));
        return JsValue.ofObject(setObj);
      }
      case 'Map': {
        // `new Map([["a", 1], ["b", 2]])` / `new Map(otherMap)`：原先构造参数被忽略
        const keys: JsValue[] = [];
        const vals: JsValue[] = [];
        const putKey = (k: JsValue, v: JsValue): void => {
          for (let i = 0; i < keys.length; i++) {
            if (jsEquals(keys[i], k, false)) {
              vals[i] = v;
              return;
            }
          }
          keys.push(k);
          vals.push(v);
        };
        if (args.length > 0) {
          const src: JsValue = args[0];
          if (src.type === JsType.ARRAY) {
            for (let i = 0; i < src.arr.length; i++) {
              const entry: JsValue = src.arr[i];
              if (entry.type === JsType.ARRAY && entry.arr.length >= 2) {
                putKey(entry.arr[0], entry.arr[1]);
              }
            }
          } else if (src.type === JsType.OBJECT) {
            const kindSlot: JsValue | undefined = src.obj.get('__kind');
            if (kindSlot !== undefined && kindSlot.type === JsType.STRING && kindSlot.str === 'map') {
              const ks: JsValue | undefined = src.obj.get('__keys');
              const vs: JsValue | undefined = src.obj.get('__vals');
              if (ks !== undefined && ks.type === JsType.ARRAY
                && vs !== undefined && vs.type === JsType.ARRAY) {
                const n: number = Math.min(ks.arr.length, vs.arr.length);
                for (let i = 0; i < n; i++) {
                  putKey(ks.arr[i], vs.arr[i]);
                }
              }
            }
          }
        }
        const mapObj: Map<string, JsValue> = new Map<string, JsValue>();
        mapObj.set('__kind', JsValue.ofStr('map'));
        mapObj.set('__keys', JsValue.ofArray(keys));
        mapObj.set('__vals', JsValue.ofArray(vals));
        mapObj.set('size', JsValue.ofNum(keys.length));
        return JsValue.ofObject(mapObj);
      }
      case 'Error':
      case 'TypeError':
      case 'RangeError': {
        // 上游 Rhino 里 Error 是对象，`e.message` 能取到；本工程原先拿不到（catch 里 e 只是字符串）
        const msg: string = args.length > 0 ? toJsString(args[0]) : '';
        const errObj: Map<string, JsValue> = new Map<string, JsValue>();
        errObj.set('message', JsValue.ofStr(msg));
        errObj.set('name', JsValue.ofStr(name));
        errObj.set('stack', JsValue.ofStr(name + ': ' + msg));
        return JsValue.ofObject(errObj);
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
      const mapFn: JsValue = args.length > 1 ? args[1] : JsValue.undefined();
      const items: JsValue[] = [];
      if (src.type === JsType.ARRAY) {
        for (let i = 0; i < src.arr.length; i++) {
          items.push(src.arr[i]);
        }
      } else if (src.type === JsType.STRING) {
        for (let i = 0; i < src.str.length; i++) {
          items.push(JsValue.ofStr(src.str.charAt(i)));
        }
      } else if (src.type === JsType.OBJECT) {
        // Set / Map 是本解释器的对象句柄（见 newBuiltin）；Array.from(new Set(...))
        // 在真源里用于去重后转数组，原先一律返回空数组。
        const kindSlot: JsValue | undefined = src.obj.get('__kind');
        const kind: string = kindSlot !== undefined && kindSlot.type === JsType.STRING ? kindSlot.str : '';
        const inner: JsValue | undefined = src.obj.get('__items');
        if (kind === 'map') {
          const ks: JsValue | undefined = src.obj.get('__keys');
          const vs: JsValue | undefined = src.obj.get('__vals');
          if (ks !== undefined && ks.type === JsType.ARRAY
            && vs !== undefined && vs.type === JsType.ARRAY) {
            const n: number = Math.min(ks.arr.length, vs.arr.length);
            for (let i = 0; i < n; i++) {
              items.push(JsValue.ofArray([ks.arr[i], vs.arr[i]]));
            }
          }
        } else if (kind === 'set' || (inner !== undefined && inner.type === JsType.ARRAY)) {
          if (inner !== undefined && inner.type === JsType.ARRAY) {
            for (let i = 0; i < inner.arr.length; i++) {
              items.push(inner.arr[i]);
            }
          }
        } else {
          // 类数组：`Array.from({length: 3}, (_, i) => i)`
          const lenSlot: JsValue | undefined = src.obj.get('length');
          if (lenSlot !== undefined && lenSlot.type === JsType.NUMBER) {
            const len: number = Math.min(Math.max(Math.trunc(lenSlot.num), 0), 10000);
            for (let i = 0; i < len; i++) {
              const v: JsValue | undefined = src.obj.get(String(i));
              items.push(v === undefined ? JsValue.undefined() : v);
            }
          }
        }
      }
      if (mapFn.type === JsType.FUNCTION) {
        const mapped: JsValue[] = [];
        for (let i = 0; i < items.length; i++) {
          mapped.push(this.invokeFunction(mapFn, [items[i], JsValue.ofNum(i)]));
        }
        return JsValue.ofArray(mapped);
      }
      return JsValue.ofArray(items);
    }
    if (name === 'Array.of') {
      return JsValue.ofArray(args.slice());
    }
    if (name === 'Object.is') {
      const a: JsValue = args.length > 0 ? args[0] : JsValue.undefined();
      const b: JsValue = args.length > 1 ? args[1] : JsValue.undefined();
      // Object.is 的两个特例：NaN 相等、+0 与 -0 不等
      if (a.type === JsType.NUMBER && b.type === JsType.NUMBER) {
        if (Number.isNaN(a.num) && Number.isNaN(b.num)) {
          return JsValue.ofBool(true);
        }
        if (a.num === 0 && b.num === 0) {
          return JsValue.ofBool(1 / a.num === 1 / b.num);
        }
        return JsValue.ofBool(a.num === b.num);
      }
      if (a.type !== b.type) {
        return JsValue.ofBool(false);
      }
      if (a.type === JsType.UNDEFINED || a.type === JsType.NULL) {
        return JsValue.ofBool(true);
      }
      if (a.type === JsType.STRING) {
        return JsValue.ofBool(a.str === b.str);
      }
      if (a.type === JsType.BOOLEAN) {
        return JsValue.ofBool(a.bool === b.bool);
      }
      // 对象/数组/函数按引用比较（解释器里就是同一实例）
      return JsValue.ofBool(a === b);
    }
    if (name === 'Object.fromEntries') {
      const src: JsValue = args.length > 0 ? args[0] : JsValue.undefined();
      const out: Map<string, JsValue> = new Map<string, JsValue>();
      if (src.type === JsType.ARRAY) {
        for (const pair of src.arr) {
          if (pair.type === JsType.ARRAY && pair.arr.length >= 2) {
            out.set(toJsString(pair.arr[0]), pair.arr[1]);
          }
        }
      } else if (src.type === JsType.OBJECT) {
        src.obj.forEach((v: JsValue, k: string) => {
          out.set(k, v);
        });
      }
      return JsValue.ofObject(out);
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
      // 标准语义是**原地修改** args[0] 并返回它；原先总造新对象，
      // `Object.assign(o, {b:2}); o.b` 会拿不到 b（真源有 8 处在用）。
      const hasTarget: boolean = args.length > 0 && args[0].type === JsType.OBJECT;
      const target: Map<string, JsValue> = hasTarget ? args[0].obj : new Map<string, JsValue>();
      for (let i = 1; i < args.length; i++) {
        if (args[i].type === JsType.OBJECT) {
          args[i].obj.forEach((v: JsValue, k: string): void => {
            target.set(k, v);
          });
        }
      }
      return hasTarget ? args[0] : JsValue.ofObject(target);
    }
    if (name === 'Object.create') {
      // 本解释器没有原型链：`Object.create(null)` 返回空字典；传入对象时浅拷贝其可枚举属性
      const out: Map<string, JsValue> = new Map<string, JsValue>();
      if (args.length > 0 && args[0].type === JsType.OBJECT) {
        args[0].obj.forEach((v: JsValue, k: string): void => {
          out.set(k, v);
        });
      }
      return JsValue.ofObject(out);
    }
    if (name === 'Object.freeze' || name === 'Object.seal') {
      return args.length > 0 ? args[0] : JsValue.undefined();
    }
    if (name === 'Object.getOwnPropertyNames') {
      const out: JsValue[] = [];
      if (args.length > 0 && args[0].type === JsType.OBJECT) {
        args[0].obj.forEach((v: JsValue, k: string): void => {
          out.push(JsValue.ofStr(k));
        });
      } else if (args.length > 0 && args[0].type === JsType.ARRAY) {
        for (let i = 0; i < args[0].arr.length; i++) {
          out.push(JsValue.ofStr(`${i}`));
        }
        out.push(JsValue.ofStr('length'));
      }
      return JsValue.ofArray(out);
    }
    if (name === 'Number.parseInt') {
      return JsValue.ofNum(jsParseInt(args.length > 0 ? toJsString(args[0]) : '',
        args.length > 1 ? toNumber(args[1]) : 0));
    }
    // Number 命名空间的其余静态方法：Rhino 里都是标准 ES5/ES6，书源会用来做数值校验
    if (name === 'Number.parseFloat') {
      return JsValue.ofNum(jsParseFloat(args.length > 0 ? toJsString(args[0]) : ''));
    }
    if (name === 'Number.isInteger') {
      const v: JsValue = args.length > 0 ? args[0] : JsValue.undefined();
      return JsValue.ofBool(v.type === JsType.NUMBER && Number.isFinite(v.num)
        && Math.trunc(v.num) === v.num);
    }
    if (name === 'Number.isFinite') {
      const v: JsValue = args.length > 0 ? args[0] : JsValue.undefined();
      return JsValue.ofBool(v.type === JsType.NUMBER && Number.isFinite(v.num));
    }
    if (name === 'Number.isNaN') {
      const v: JsValue = args.length > 0 ? args[0] : JsValue.undefined();
      return JsValue.ofBool(v.type === JsType.NUMBER && Number.isNaN(v.num));
    }
    if (name === 'Number.isSafeInteger') {
      const v: JsValue = args.length > 0 ? args[0] : JsValue.undefined();
      return JsValue.ofBool(v.type === JsType.NUMBER && Number.isSafeInteger(v.num));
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
    if (name.indexOf('source.') === 0) {
      return this.callObjectBinding('source', name.substring(7), args);
    }
    if (name.indexOf('book.') === 0) {
      return this.callObjectBinding('book', name.substring(5), args);
    }
    if (name.indexOf('chapter.') === 0) {
      return this.callObjectBinding('chapter', name.substring(8), args);
    }
    throw new JsEvalError(`不支持的内置函数：${name}`);
  }

  /**
   * source 对象的方法调用（上游 BookSource 的成员）。
   *
   * 只依赖 sharedVars：source.getKey() 取 @sourceKey，
   * put/get/getVariable/setVariable 读写书源级变量表 —— 与 java.put/java.get 同一份，
   * 这样 searchUrl 段的 `source.put(...)` 到了 bookList 段也能 get 到。
   */
  /**
   * `source.xxx()` / `book.xxx()` / `chapter.xxx()` 的统一实现。
   *
   * 上游这三个都是 Java 对象，书源会直接调 `getVariable(k)` / `put(k,v)`。
   * 本工程只有一份「书源共享变量表」（source 语义），所以：
   *   ① `getVariable` / `get` / `getString` 先查共享表；
   *   ② 查不到再退回**该对象自身的同名字段**（`book.name`、`chapter.title` …），
   *      因为 `book.getVariable('name')` 这类写法在真实书源里就是取字段；
   *   ③ `put` / `setVariable` 一律写共享表（章节级变量与书源级共用一张表，
   *      上游是分开的，但书源实测不依赖二者隔离）。
   */
  private callObjectBinding(kind: string, method: string, args: JsValue[]): JsValue {
    const key: string = args.length > 0 ? toJsString(args[0]) : '';
    const vars: Map<string, string> | null = this.sharedVars;
    switch (method) {
      case 'getKey':
        return JsValue.ofStr(vars === null ? '' : (vars.get('@sourceKey') || ''));
      case 'get':
      case 'getVariable':
      case 'getString': {
        const shared: string | undefined = vars === null ? undefined : vars.get(key);
        if (shared !== undefined && shared.length > 0) {
          return JsValue.ofStr(shared);
        }
        return JsValue.ofStr(this.objectField(kind, key));
      }
      case 'put':
      case 'putVariable':
      case 'setVariable': {
        const value: string = args.length > 1 ? toJsString(args[1]) : '';
        if (vars !== null) {
          vars.set(key, value);
        }
        return JsValue.ofStr(value);
      }
      // ── 登录信息（上游 BaseSource.getLoginHeaderMap / getLoginInfoMap）──
      // 书源写法是 `source.getLoginHeaderMap().get("x-csrftoken")`，
      // 所以必须返回**可 .get() 的对象**（带 __kind='map' 的集合值），不能返回字符串。
      case 'getLoginHeaderMap':
        return this.jsMapValue(this.host === null ? [] : this.host.hostGetLoginHeaderMap());
      case 'getLoginInfoMap':
        return this.jsMapValue(this.host === null ? [] : this.host.hostGetLoginInfoMap());
      // getLoginHeader / getLoginInfo 上游返回**原始 JSON 串**（不是 Map）
      case 'getLoginHeader':
        return JsValue.ofStr(this.host === null ? '' : JsInterp.mapRowsToJson(
          this.host.hostGetLoginHeaderMap()));
      case 'getLoginInfo':
        return JsValue.ofStr(this.host === null ? '' : JsInterp.mapRowsToJson(
          this.host.hostGetLoginInfoMap()));
      case 'putLoginHeader': {
        // 上游同时把 Cookie 落盘；这里交给宿主统一处理
        const json: string = args.length > 0 ? toJsString(args[0]) : '';
        if (this.host !== null) {
          this.host.hostPutLoginHeader(json);
        }
        return JsValue.ofStr(json);
      }
      case 'putLoginInfo': {
        const json: string = args.length > 0 ? toJsString(args[0]) : '';
        if (this.host !== null) {
          this.host.hostPutLoginInfo(json);
        }
        return JsValue.ofStr(json);
      }
      // 以下三个是「改书源/书籍运行期状态」的调用。本工程没有可写的活对象，
      // 返回空串即可 —— 书源基本都是「调用后不校验返回值」。
      case 'putConcurrent':
      case 'setReverseToc':
      case 'setUseReplaceRule':
        return JsValue.ofStr('');
      case 'getJava':
        return this.global.has('java') ? this.global.get('java') : JsValue.ofNative('java');
      case 'isLocal':
        return JsValue.ofBool(false);
      // 布尔字段的方法形式：`chapter.isVip()` 与 `chapter.isVip` 都接受
      case 'isVip':
      case 'isPay':
      case 'isVolume':
        return JsValue.ofBool(this.objectBool(kind, method));
      case 'getTag':
        return JsValue.ofStr(this.objectField(kind, 'bookSourceName'));
      default:
        return JsValue.ofStr('');
    }
  }

  /** 把 "k: v" 行数组还原成 JSON 对象串（getLoginHeader 的返回值语义） */
  static mapRowsToJson(rows: string[]): string {
    const parts: string[] = [];
    for (let i: number = 0; i < rows.length; i++) {
      const row: string = rows[i];
      const sep: number = row.indexOf(':');
      if (sep <= 0) {
        continue;
      }
      const k: string = row.substring(0, sep).trim();
      const v: string = row.substring(sep + 1).trim();
      parts.push(`${JSON.stringify(k)}:${JSON.stringify(v)}`);
    }
    return `{${parts.join(',')}}`;
  }

  /**
   * 把 "k: v" 行数组包成一个 JS Map 值（`__kind='map'` + `__keys`/`__vals`）。
   * 这样 `x.get("k")` / `x.has("k")` / `x.size()` 都由 JsBuiltins 的集合分派处理。
   */
  private jsMapValue(rows: string[]): JsValue {
    const obj: Map<string, JsValue> = new Map<string, JsValue>();
    obj.set('__kind', JsValue.ofStr('map'));
    const keys: JsValue[] = [];
    const vals: JsValue[] = [];
    for (let i: number = 0; i < rows.length; i++) {
      const row: string = rows[i];
      const sep: number = row.indexOf(':');
      if (sep <= 0) {
        continue;
      }
      keys.push(JsValue.ofStr(row.substring(0, sep).trim()));
      vals.push(JsValue.ofStr(row.substring(sep + 1).trim()));
    }
    obj.set('__keys', JsValue.ofArray(keys));
    obj.set('__vals', JsValue.ofArray(vals));
    obj.set('size', JsValue.ofNum(keys.length));
    return JsValue.ofObject(obj);
  }

  /** 从当前脚本作用域取 source/book/chapter 的字段值（取不到返回空串） */
  private objectField(kind: string, field: string): string {
    const scope: JsScope | null = this.scriptScope;
    if (scope === null || field.length === 0) {
      return '';
    }
    if (!scope.has(kind)) {
      return '';
    }
    const obj: JsValue = scope.get(kind);
    if (obj === null || obj === undefined || obj.type !== JsType.OBJECT) {
      return '';
    }
    const v: JsValue | undefined = obj.obj.get(field);
    return v === undefined ? '' : toJsString(v);
  }

  /** 同 objectField，但返回布尔（`chapter.isVip()` 这类方法形式的字段读取） */
  private objectBool(kind: string, field: string): boolean {
    const scope: JsScope | null = this.scriptScope;
    if (scope === null || field.length === 0 || !scope.has(kind)) {
      return false;
    }
    const obj: JsValue = scope.get(kind);
    if (obj === null || obj === undefined || obj.type !== JsType.OBJECT) {
      return false;
    }
    const v: JsValue | undefined = obj.obj.get(field);
    if (v === undefined) {
      return false;
    }
    if (v.type === JsType.BOOLEAN) {
      return v.bool;
    }
    const s: string = toJsString(v);
    return s === 'true';
  }

  /**
   * `cookie.*` 对象（上游 Help/js/ControlJsExtensions 的 cookie 绑定）。
   *
   * 真实书源里最常用的是 `cookie.getKey(url, name)` —— 起点系源用它取 `_csrfToken`
   * 拼进搜索 URL（4083 个启用源里 1580 处）。取不到返回空串，书源自己判空。
   */
  private callCookieObject(method: string, args: JsValue[]): JsValue {
    const url: string = args.length > 0 ? toJsString(args[0]) : '';
    switch (method) {
      case 'getKey': {
        const name: string = args.length > 1 ? toJsString(args[1]) : '';
        return JsValue.ofStr(this.host === null ? '' : this.host.hostCookieGetKey(url, name));
      }
      case 'getCookie':
        return this.callNative('java.getCookie', args, JsValue.ofNative('java'));
      case 'setCookie': {
        // 上游签名 (url, value)；也兼容 (url, name, value) 的三参写法
        const value: string = args.length > 1 ? toJsString(args[1]) : '';
        if (this.host !== null && url.length > 0 && value.length > 0) {
          this.host.hostCookieSet(url, value);
        }
        return JsValue.ofStr('');
      }
      case 'removeCookie': {
        const name: string = args.length > 1 ? toJsString(args[1]) : '';
        if (this.host !== null) {
          this.host.hostCookieRemove(url, name);
        }
        return JsValue.ofStr('');
      }
      case 'replaceCookie': {
        const value: string = args.length > 1 ? toJsString(args[1]) : '';
        if (this.host !== null && url.length > 0 && value.length > 0) {
          this.host.hostCookieSet(url, value);
        }
        return JsValue.ofStr('');
      }
      default:
        return JsValue.ofStr('');
    }
  }

  /**
   * `cache.*` 对象（上游 CacheManager 的 JS 门面）。
   *
   * 书源用它记设备 ID、签到状态、临时 token（4083 源里 get 122 处 / put 89 处）。
   * 内存层与持久化层都由宿主实现；`cache && cache.get` 这种存在性判断要求对象恒存在。
   */
  private callCacheObject(method: string, args: JsValue[]): JsValue {
    const key: string = args.length > 0 ? toJsString(args[0]) : '';
    switch (method) {
      case 'get':
      case 'getFromMemory':
        return JsInterp.cacheValueOf(
          this.host === null || key.length === 0 ? '' : this.host.hostCacheGet(key));
      case 'put':
      case 'putMemory': {
        // 上游 CacheManager 能存任意对象，书源会写
        // `cache.getFromMemory('x').ruleContent.xxx`。这里对象/数组存成 JSON 文本，
        // 读的时候再还原成对象，语义才对得上。
        const value: JsValue = args.length > 1 ? args[1] : JsValue.undefined();
        const text: string = (value.type === JsType.OBJECT || value.type === JsType.ARRAY)
          ? jsonStringify(value, 0) : toJsString(value);
        if (this.host !== null && key.length > 0) {
          this.host.hostCachePut(key, text);
        }
        return value;
      }
      case 'delete':
      case 'deleteMemory': {
        if (this.host !== null && key.length > 0) {
          this.host.hostCacheDelete(key);
        }
        return JsValue.ofStr('');
      }
      case 'getFile':
        return JsValue.ofStr(this.host === null || key.length === 0 ? '' : this.host.hostCacheGetFile(key));
      case 'putFile': {
        const value: string = args.length > 1 ? toJsString(args[1]) : '';
        if (this.host !== null && key.length > 0) {
          this.host.hostCachePutFile(key, value);
        }
        return JsValue.ofStr(value);
      }
      default:
        return JsValue.ofStr('');
    }
  }

  /**
   * 缓存值还原：JSON 对象/数组文本还原成对象，其余保持字符串。
   * 书源既会 `cache.put('k','纯文本')` 也会 `cache.put('k',{...})`，两种都要能取回来。
   */
  static cacheValueOf(raw: string): JsValue {
    const t: string = raw.trim();
    if (t.length === 0) {
      return JsValue.ofStr('');
    }
    const c: string = t.charAt(0);
    if (c === '{' || c === '[') {
      try {
        return jsonParseToValue(t);
      } catch (e) {
        return JsValue.ofStr(raw);
      }
    }
    return JsValue.ofStr(raw);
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
  /** Set 去重：按 JS 严格相等判断是否已存在 */
  private static setHas(items: JsValue[], v: JsValue): boolean {
    for (let i = 0; i < items.length; i++) {
      if (jsEquals(items[i], v, false)) {
        return true;
      }
    }
    return false;
  }

  private static setAdd(items: JsValue[], v: JsValue): void {
    if (!JsInterp.setHas(items, v)) {
      items.push(v);
    }
  }

  /** 取当前脚本作用域里的 `source` 绑定（对象）；没有则 null */
  private boundSource(): JsValue | null {
    const scope: JsScope | null = this.scriptScope;
    if (scope === null || !scope.has('source')) {
      return null;
    }
    const src: JsValue = scope.get('source');
    if (src.type !== JsType.OBJECT) {
      return null;
    }
    return src;
  }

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
      // ── 文件族（同步 fs.*Sync，字节走 base64）──
      case 'getFile':
        // 上游返回 java.io.File；这里给 JSON 快照（属性可读、方法不可调）
        return JsValue.ofStr(JsFileApi.statJson(arg0));
      case 'readFile':
        return JsValue.ofStr(JsFileApi.readBase64(arg0));
      case 'readTxtFile':
        return JsValue.ofStr(JsFileApi.readText(arg0, args.length > 1 ? toJsString(args[1]) : ''));
      case 'deleteFile':
        return JsValue.ofBool(JsFileApi.delete(arg0));
      case 'existFile':
      case 'fileExist':
        return JsValue.ofBool(JsFileApi.exists(arg0));
      case 'getTxtInFolder':
        return JsValue.ofStr(JsFileApi.txtInFolder(arg0));
      // ── 压缩包族（NDK zlib 同步解，cpp/zip_reader.cpp）──
      case 'unzipFile':
      case 'unArchiveFile':
      case 'un7zFile':
      case 'unrarFile': {
        // 上游这三个**都指向 ArchiveUtils.deCompress**（按内容判格式），所以这里统一分派：
        // zip → 解压；其它格式 → 明确报错（不静默返回空）
        const zipPath: string = arg0.trim();
        if (zipPath.length === 0) {
          return JsValue.ofStr('');
        }
        const dest: string = JsInterp.unzipDestOf(zipPath);
        if (dest.length === 0) {
          return JsValue.ofStr('');
        }
        if (!ZipNative.looksLikeZip(zipPath)) {
          throw new JsEvalError(
            `java.${method}() 只支持 zip（含伪装成 .rar/.7z 扩展名的 zip 包）；` +
            '真正的 rar/7z 需要对应解码库，本工程没有（NDK 也没带 liblzma）');
        }
        const count: number = ZipNative.extractAll(zipPath, dest);
        return JsValue.ofStr(count > 0 ? dest : '');
      }
      case 'getZipStringContent':
      case 'getTxtFileInZip':
      case 'get7zStringContent': {
        // 上游签名：getZipStringContent(url, path[, charset])
        //   url = http 地址（下载） / 十六进制串（内嵌）/ 本地路径；path = 包内路径
        const bytes: Uint8Array = JsInterp.archiveBytesOf(arg0, this.http);
        if (bytes.length === 0) {
          return JsValue.ofStr('');
        }
        const entryName: string = args.length > 1 ? toJsString(args[1]).trim() : '';
        const localPath: string = bytes.length === 0 ? arg0.trim() : '';
        const raw: Uint8Array = JsInterp.zipEntryBytes(bytes, entryName, null, localPath);
        if (raw.length === 0) {
          return JsValue.ofStr('');
        }
        const charset: string = args.length > 2 ? toJsString(args[2]).trim() : '';
        if (charset.length > 0) {
          try {
            return JsValue.ofStr(Codec.decodeBytes(raw, charset));
          } catch (raw2) {
            // 落到下面的 utf-8
          }
        }
        return JsValue.ofStr(Codec.utf8String(raw));
      }
      case 'getZipByteArrayContent':
      case 'get7zByteArrayContent': {
        const bytes: Uint8Array = JsInterp.archiveBytesOf(arg0, this.http);
        if (bytes.length === 0) {
          return JsValue.ofArray([]);
        }
        const entryName: string = args.length > 1 ? toJsString(args[1]).trim() : '';
        const localPath: string = bytes.length === 0 ? arg0.trim() : '';
        const raw: Uint8Array = JsInterp.zipEntryBytes(bytes, entryName,
          ['.jpg', '.jpeg', '.png', '.webp', '.gif'], localPath);
        const arr: JsValue[] = [];
        for (let i: number = 0; i < raw.length; i++) {
          arr.push(JsValue.ofNum(raw[i]));
        }
        return JsValue.ofArray(arr);
      }
      case 'zipFileList':
        return JsValue.ofStr(JSON.stringify(ZipNative.list(arg0)));
      case 'getRarStringContent':
      case 'getRarByteArrayContent':
        // 上游靠 junrar；鸿蒙侧没有可用的 RAR 解码库，明确报错好过静默返回空
        throw new JsEvalError(
          `java.${method}() 需要 RAR 解码能力，本工程未内置（上游用 junrar）；` +
          'RAR 格式的书源请改用 zip 资源或直接给出 http 地址');
      case 'importScript':
        throw new JsEvalError(
          `java.${method}() 需要把外部脚本载入当前作用域，同步解释器没有这个能力；` +
          '请把脚本内容内联到规则里');
      case 'writeTxtFile':
        // 上游没有这个；书源里偶见，按同样语义支持（写文本）
        return JsValue.ofBool(JsFileApi.writeBytes(arg0,
          Codec.utf8Bytes(args.length > 1 ? toJsString(args[1]) : '')));
      case 'downloadFile':
        return this.javaDownloadFile(args);
      case 'cacheFile':
        // 上游 cacheFile(url[, saveTime]) 是带过期时间的下载缓存；这里等价于下载到缓存目录
        return this.javaDownloadFile(args);
      // ── 补齐上游其余 java.* 里能纯逻辑实现的部分 ──
      case 'base64DecodeToByteArray': {
        // 上游返回 ByteArray；这里按既有约定（strToBytes / hexDecodeToByteArray）
        // 给数字数组 —— ArkWeb/解释器之间传字节只能这么传
        const bytes: Uint8Array = Codec.base64DecodeBytes(arg0);
        const arr: JsValue[] = [];
        for (let i: number = 0; i < bytes.length; i++) {
          arr.push(JsValue.ofNum(bytes[i]));
        }
        return JsValue.ofArray(arr);
      }
      case 's2t':
        return JsValue.ofStr(cjkS2t(arg0));
      case 't2s':
        return JsValue.ofStr(cjkT2s(arg0));
      // ── 阅读设置 / 主题（对齐上游 getReadBookConfig / getThemeMode 等）──
      case 'getReadBookConfig':
      case 'getReadBookConfigMap':
        // 上游返回 durConfig 的 JSON / Map；这里给本应用**真正持久化的**阅读设置 JSON
        return JsValue.ofStr(JsInterp.readingSettingsJson());
      case 'getThemeMode': {
        const mode: JsValue = JsInterp.readingSettingsField('themeMode');
        return mode;
      }
      case 'getThemeConfig':
      case 'getThemeConfigMap':
        return JsValue.ofStr(JsInterp.readingSettingsJson());
      case 'androidId':
        // 鸿蒙没有 androidId；给设备标识，语义等价（个别源拿它做设备绑定）
        return JsValue.ofStr(this.host === null ? '' : this.host.hostDeviceId());
      case 'getSource': {
        // 上游 java.getSource() 返回当前 BookSource；书源常写 java.getSource().getKey()
        const src: JsValue | null = this.boundSource();
        return src === null ? JsValue.null() : src;
      }
      case 'getTag': {
        const src: JsValue | null = this.boundSource();
        if (src === null) {
          return JsValue.ofStr('');
        }
        const tag: JsValue | undefined = src.obj.get('bookSourceGroup');
        return tag === undefined ? JsValue.ofStr('') : tag;
      }
      case 'setBaseUrl':
        // 上游 java.setBaseUrl(url)：换掉后续相对地址的基址
        if (this.host !== null && arg0.length > 0) {
          this.host.hostInitUrl(arg0);
        }
        return JsValue.ofStr('');
      // ── 字体反爬（对应上游 QueryTTF + JsExtensions.replaceFont）──
      case 'queryTTF':
      case 'queryBase64TTF':
        return this.javaQueryTtf(args.length > 0 ? args[0] : null);
      case 'replaceFont':
        return this.javaReplaceFont(args);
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
      case 'HMacHex': {
        // 上游签名：HMacHex(algorithm, key, data[, upper])
        const algo: string = args.length > 0 ? toJsString(args[0]) : 'HmacSHA256';
        const key: string = args.length > 1 ? toJsString(args[1]) : '';
        const data: string = args.length > 2 ? toJsString(args[2]) : '';
        const upper: boolean = args.length > 3 ? (args[3].type === JsType.BOOLEAN && args[3].bool) : false;
        try {
          return JsValue.ofStr(Crypto.hmacHex(algo, key, data, upper));
        } catch (e) {
          throw new JsEvalError(`java.HMacHex 失败：${(e as Error).message}`);
        }
      }
      case 'createSymmetricCrypto': {
        // transformation 形如 "AES/ECB/PKCS5Padding"；key/iv 缺省空串
        const transformation: string = args.length > 0 ? toJsString(args[0]) : 'AES';
        const key: string = args.length > 1 ? toJsString(args[1]) : '';
        const iv: string = args.length > 2 ? toJsString(args[2]) : '';
        return JsValue.ofNative(`@crypto|${transformation}|${key}|${iv}`);
      }
      case 'createAsymmetricCrypto': {
        const transformation: string = args.length > 0 ? toJsString(args[0]) : 'RSA';
        return JsValue.ofNative(`@asym|${transformation}`);
      }
      case 'createSign': {
        const algorithm: string = args.length > 0 ? toJsString(args[0]) : 'MD5';
        return JsValue.ofNative(`@sign|${algorithm}`);
      }
      // ── 加密便捷别名（上游 JsEncodeUtils 标了 @Deprecated，但真实书源大量在用：
      //    4083 个启用源里 aesBase64DecodeToString 39 个、3DES 6 个、DES 5 个、HMacBase64 3 个）──
      case 'aesBase64DecodeToString':
      case 'aesBase64DecodeToByteArray': {
        // 上游签名：(str, key, transformation, iv)
        // 默认值对齐 SimmetricCryptoAndroid：AES/CBC/PKCS5Padding + 全零 IV
        const data: string = args.length > 0 ? toJsString(args[0]) : '';
        const key: string = args.length > 1 ? toJsString(args[1]) : '';
        const transformation: string = args.length > 2 ? toJsString(args[2]) : 'AES/CBC/PKCS5Padding';
        const iv: string = args.length > 3 ? toJsString(args[3]) : '0000000000000000';
        const tm: string[] = this.splitTransformation(transformation);
        try {
          const bytes: Uint8Array = Crypto.aesDecryptToBytes(data, key, tm[1], iv);
          return method === 'aesBase64DecodeToByteArray'
            ? bytesToJsArray(bytes) : JsValue.ofStr(Codec.utf8String(bytes));
        } catch (e) {
          throw new JsEvalError(`java.${method}() 失败：${(e as Error).message}`);
        }
      }
      case 'desEncodeToBase64String': {
        // 上游签名：(data, key, transformation, iv)，默认 DES/ECB/PKCS5Padding
        const data: string = args.length > 0 ? toJsString(args[0]) : '';
        const key: string = args.length > 1 ? toJsString(args[1]) : '';
        const transformation: string = args.length > 2 ? toJsString(args[2]) : 'DES/ECB/PKCS5Padding';
        const iv: string = args.length > 3 ? toJsString(args[3]) : '';
        const tm: string[] = this.splitTransformation(transformation);
        try {
          return JsValue.ofStr(Codec.base64EncodeBytes(Crypto.desEncryptBytes(data, key, tm[1], iv)));
        } catch (e) {
          throw new JsEvalError(`java.desEncodeToBase64String() 失败：${(e as Error).message}`);
        }
      }
      case 'tripleDESEncodeBase64Str': {
        // 上游签名：(data, key, mode, padding, iv) —— 注意是 mode/padding 分开传，不是 transformation。
        // 密钥长度决定密钥强度：16 字节 2-key、24 字节 3-key（Crypto 内部归一）。
        const data: string = args.length > 0 ? toJsString(args[0]) : '';
        const key: string = args.length > 1 ? toJsString(args[1]) : '';
        const mode: string = args.length > 2 ? toJsString(args[2]) : 'ECB';
        const iv: string = args.length > 4 ? toJsString(args[4]) : '';
        try {
          return JsValue.ofStr(Codec.base64EncodeBytes(Crypto.desEncryptBytes(data, key, mode, iv)));
        } catch (e) {
          throw new JsEvalError(`java.tripleDESEncodeBase64Str() 失败：${(e as Error).message}`);
        }
      }
      case 'HMacBase64': {
        // 上游签名：(data, algorithm, key) —— 与 HMacHex 的 (algorithm,key,data) 顺序相反，别搞混
        const data: string = args.length > 0 ? toJsString(args[0]) : '';
        const algorithm: string = args.length > 1 ? toJsString(args[1]) : 'HmacMD5';
        const key: string = args.length > 2 ? toJsString(args[2]) : '';
        try {
          return JsValue.ofStr(Crypto.hmacBase64(algorithm, key, data));
        } catch (e) {
          throw new JsEvalError(`java.HMacBase64() 失败：${(e as Error).message}`);
        }
      }
      // ── 宿主上下文查询 ──
      case 'getCookie':
        return JsValue.ofStr((this.host !== null) ? this.host.hostGetCookie() : '');
      case 'clearCookie': {
        if (this.host !== null) {
          this.host.hostClearCookie();
        }
        return JsValue.ofStr('');
      }
      case 'removeCookie': {
        if (this.host !== null) {
          this.host.hostRemoveCookie(arg0);
        }
        return JsValue.ofStr('');
      }
      case 'deviceID':
        return JsValue.ofStr((this.host !== null) ? this.host.hostDeviceId() : '');
      case 'getHeaderMap': {
        const map: Map<string, JsValue> = new Map<string, JsValue>();
        if (this.host !== null) {
          const lines: string[] = this.host.hostGetHeaderMap();
          for (let i: number = 0; i < lines.length; i++) {
            const colon: number = lines[i].indexOf(':');
            if (colon > 0) {
              map.set(lines[i].substring(0, colon).trim(), JsValue.ofStr(lines[i].substring(colon + 1).trim()));
            }
          }
        }
        return JsValue.ofObject(map);
      }
      case 'initUrl': {
        if (this.host !== null) {
          this.host.hostInitUrl(arg0);
        }
        return JsValue.ofStr('');
      }
      // ── 书源请求刷新上层（无 UI 上下文时上游也是无操作，这里记录下来）──
      case 'refreshExplore':
        return JsValue.ofStr(this.host !== null ? this.host.hostRequestRefresh('explore') : '');
      case 'refreshTocUrl':
      case 'refreshBookToc':
        return JsValue.ofStr(this.host !== null ? this.host.hostRequestRefresh('tocUrl') : '');
      case 'refreshContent':
        return JsValue.ofStr(this.host !== null ? this.host.hostRequestRefresh('content') : '');
      case 'refreshBookInfo':
        return JsValue.ofStr(this.host !== null ? this.host.hostRequestRefresh('bookInfo') : '');
      // 上游 refreshBookUrl：请求上层重算「当前书籍地址」（换源后会变），语义同 tocUrl 一类
      case 'refreshBookUrl':
        return JsValue.ofStr(this.host !== null ? this.host.hostRequestRefresh('bookUrl') : '');
      case 'toString':
        return JsValue.ofStr(toJsString(args.length > 0 ? args[0] : JsValue.undefined()));
      case 'stoast':
        return JsValue.ofStr('');
      // ── UI 交互类：同步 JS 里没有 UI 线程可弹，明确降级为空（上游无 UI 时返回 null）──
      case 'openUrl':
      case 'open':
      case 'openWeb':
      case 'reLoginView':
      case 'reUiView':
      case 'upLoginData':
      case 'getVerificationCode':
      case 'getWebViewUA':
        // 后台 WebView 的 UA：与请求 UA 保持一致即可（书源用它拼 header）
        return JsValue.ofStr((this.host !== null) ? this.host.hostUserAgent() : '');
      case 'openVideoPlayer':
      case 'openBook':
      case 'searchBook':
      case 'reGetBook':
      case 'refreshBookInfoAfterChange':
        console.warn(`[java.${method}] 需要 UI 上下文，同步规则求值中跳过（返回空串）`);
        return JsValue.ofStr('');
      // ── 明确不支持：静默给错值比抛错更难查 ──
      case 'qread':
        throw new JsEvalError(`java.${method}() 尚未实现（起点渠道特定能力）`);
      case 'ajaxTestAll':
        return this.javaAjaxAll(args);
      // ═════════ WebView 系 ═════════
      //
      // `java.webView` / `webViewGetSource` / `webViewGetOverrideUrl` / `startBrowserAwait`
      // 都要在规则求值中途等异步结果。实现走**重放**（见文件下方"需要异步的能力"那组
      // 分支与 JsAsyncOp 的说明）：同步入口会明确报错，异步入口
      // （AnalyzeRule.getStringAsync）能真正跑到。
      //
      // 声明式用法（URL 选项 {"webView":true,"webJs":"..."}）不依赖这些方法：
      // AnalyzeUrl.send() 里由 HiddenWebViewHost 渲染并执行 webJs。
      case 'startBrowser':
      case 'startBrowserDp':
      case 'showBrowser': {
        // 上游：打开前台浏览器让用户手动登录，cookie 落盘后后续请求自动带上。
        // 这里同样**不等待**用户操作（要等的是 startBrowserAwait，那个同步求值里做不到）。
        // startBrowserDp：上游把 dp 尺寸也传给弹窗，鸿蒙侧自适应，忽略该参数。
        const url: string = arg0.trim();
        if (url.length === 0) {
          return JsValue.ofStr('');
        }
        this.requireHost(method).hostOpenBrowser(url, args.length > 1 ? toJsString(args[1]) : '');
        return JsValue.ofStr('');
      }
      // ── 需要异步的能力（WebView / 等用户操作）──
      // 走"重放"机制：同步求值跑到这里 → 抛 JsAsyncPendingError →
      // 驱动层（AnalyzeRule.getStringAsync）真正执行后再重放整段规则（见 JsAsyncOp 注释）
      case 'webView': {
        // 上游：webView(html, url, js[, cacheFirst])
        const html: string = arg0;
        const url: string = args.length > 1 ? toJsString(args[1]).trim() : '';
        const js: string = args.length > 2 ? toJsString(args[2]) : '';
        const cacheFirst: string = args.length > 3 ? toJsString(args[3]) : '';
        if (url.length === 0 && html.length === 0) {
          return JsValue.ofStr('');
        }
        return this.awaitAsync('webView', url, js, html, '', cacheFirst);
      }
      case 'webViewGetSource': {
        // 上游：webViewGetSource(html, url, js, sourceRegex, ...) —— 拿页面源码再按正则取
        const html: string = arg0;
        const url: string = args.length > 1 ? toJsString(args[1]).trim() : '';
        const js: string = args.length > 2 ? toJsString(args[2]) : '';
        const sourceRegex: string = args.length > 3 ? toJsString(args[3]) : '';
        if (url.length === 0 && html.length === 0) {
          return JsValue.ofStr('');
        }
        const page: string = this.awaitAsync('webViewSource', url, js, html, '', sourceRegex).str;
        if (sourceRegex.length === 0 || page.length === 0) {
          return JsValue.ofStr(page);
        }
        // 取第一个匹配（有捕获组返回组 1，与上游正则习惯一致）
        try {
          // P1-2: webViewGetSource 用户正则走安全编译，高危返回空串
          const re: RegExp | null = safeCompile(sourceRegex);
          if (re === null) {
            return JsValue.ofStr('');
          }
          const m: RegExpMatchArray | null = page.match(re);
          if (m === null) {
            return JsValue.ofStr('');
          }
          return JsValue.ofStr(m.length > 1 ? m[1] : m[0]);
        } catch (raw) {
          return JsValue.ofStr('');
        }
      }
      case 'webViewGetOverrideUrl': {
        // 上游用来抓 WebView 跳转后的真实地址
        const html: string = arg0;
        const url: string = args.length > 1 ? toJsString(args[1]).trim() : '';
        const js: string = args.length > 2 ? toJsString(args[2]) : '';
        const extra: string = args.length > 3 ? toJsString(args[3]) : '';
        if (url.length === 0 && html.length === 0) {
          return JsValue.ofStr('');
        }
        return this.awaitAsync('webViewOverrideUrl', url, js, html, '', extra);
      }
      case 'startBrowserAwait':
        // 上游等用户在前台浏览器操作完再返回页面内容；解析器目前返回空（见 resolveAsyncOp）
        return this.awaitAsync('browserAwait', arg0.trim(),
          args.length > 2 ? toJsString(args[2]) : '', '',
          args.length > 1 ? toJsString(args[1]) : '', '');
      case 'getVerificationCode':
        throw new JsEvalError(
          `java.${method}() 需要识别图片验证码（上游接的是打码平台），本工程未接入`)
      // ── 网络（走 native 同步 HTTP）──
      case 'ajax':
      case 'connect':
      case 'getResponse':
        return this.javaHttpGet(args);
      case 'getStrResponse':
        return JsValue.ofStr(this.httpGetRaw(arg0, [], SYNC_HTTP_TIMEOUT_MS));
      case 'post':
        return this.javaHttpPost(args);
      case 'head':
        // HEAD 在同步实现里退化为 GET（书源用 head 基本都是探连通性，不读 body）
        return JsValue.ofStr(this.httpGetRaw(arg0, [], SYNC_HTTP_TIMEOUT_MS));
      case 'ajaxAll':
        return this.javaAjaxAll(args);
      default:
        throw new JsEvalError(`不支持的 java 方法：java.${method}()`);
    }
  }

  /**
   * `java.downloadFile(url)` / `java.downloadFile(content, url)` / `java.cacheFile(url)`。
   *
   * 上游是同步阻塞下载并返回落盘路径；这里走 native 同步 HTTP（`syncGetBytes`），
   * 已取到内容时直接把内容写盘（`downloadFile(content, url)` 那种重载）。
   * 失败返回空串（书源会自行判断路径为空）。
   * 过期时间（cacheFile 的第二个参数）没有实现 —— 缓存目录由系统清理，语义上够用。
   */
  private javaDownloadFile(args: JsValue[]): JsValue {
    if (args.length === 0) {
      return JsValue.ofStr('');
    }
    const first: string = toJsString(args[0]).trim();
    if (first.length === 0) {
      return JsValue.ofStr('');
    }
    // 两个参数的形态：downloadFile(content, url) —— 内容已在手上，直接写盘
    if (args.length > 1) {
      const url: string = toJsString(args[1]).trim();
      const name: string = JsInterp.fileNameOfUrl(url);
      return JsValue.ofStr(JsFileApi.saveToCache(name, Codec.utf8Bytes(first)));
    }
    // 一个参数：url，同步取字节
    const impl: HttpProvider | null = this.http;
    if (impl === null || !(first.startsWith('http://') || first.startsWith('https://'))) {
      return JsValue.ofStr('');
    }
    const bytes: Uint8Array | null = impl.syncGetBytes(first, [], 60000);
    if (bytes === null || bytes.length === 0) {
      return JsValue.ofStr('');
    }
    return JsValue.ofStr(JsFileApi.saveToCache(JsInterp.fileNameOfUrl(first), bytes));
  }

  /**
   * 本应用持久化的阅读设置 JSON（`getReadBookConfig` / `getThemeConfig` 用）。
   *
   * 为什么直接读 prefs 而不是走 RuleHost：设置是全局的、与书源无关，
   * 而 AnalyzeRule 的宿主可能根本不在阅读页（搜索、发现、体检都会建 analyzer）。
   * 注意 `'readingSettings'` 这个 key 与 `SettingsViewModel.SETTINGS_STORE_KEY` 同值 ——
   * 这里刻意写字面量，避免 rule 层 import viewmodel 造成循环依赖。
   */
  private static readingSettingsJson(): string {
    try {
      if (!PrefsSettingsStore.isReady()) {
        return '{}';
      }
      const blob: string = PrefsSettingsStore.readText('readingSettings', '');
      if (blob.length === 0) {
        return '{}';
      }
      JSON.parse(blob);      // 只返回合法 JSON，脏数据给 {}
      return blob;
    } catch (raw) {
      return '{}';
    }
  }

  /** 从阅读设置里取一个字段（取不到给空串；`themeMode` 这类字段书源只读） */
  private static readingSettingsField(name: string): JsValue {
    const blob: string = JsInterp.readingSettingsJson();
    if (blob === '{}') {
      return JsValue.ofStr('');
    }
    try {
      const obj: Record<string, ESObject> = JSON.parse(blob) as Record<string, ESObject>;
      const value: ESObject = obj[name];
      if (value === undefined || value === null) {
        return JsValue.ofStr('');
      }
      return JsValue.ofStr(`${value}`);
    } catch (raw) {
      return JsValue.ofStr('');
    }
  }

  /**
   * 压缩包字节来源（对齐上游 `getZipByteArrayContent` 的三种入参）：
   *   · http(s) 地址 → 同步下载
   *   · 十六进制串 → 直接还原（书源把 zip 内嵌在规则里时用）
   *   · 本地路径 → 交给 native 直接读（不解码，省一次内存拷贝）
   * 返回值：字节（本地路径情况返回空数组，由 `zipEntryBytes` 走文件分支）
   */
  private static archiveBytesOf(spec: string, http: HttpProvider | null): Uint8Array {
    const s: string = spec.trim();
    if (s.length === 0) {
      return new Uint8Array(0);
    }
    if (s.startsWith('http://') || s.startsWith('https://')) {
      if (http === null) {
        return new Uint8Array(0);
      }
      const bytes: Uint8Array | null = http.syncGetBytes(s, [], 60000);
      return bytes === null ? new Uint8Array(0) : bytes;
    }
    // 纯十六进制（偶数长度、只含 0-9a-fA-F）
    if (s.length >= 8 && s.length % 2 === 0 && /^[0-9a-fA-F]+$/.test(s)) {
      try {
        return Codec.fromHex(s);
      } catch (raw) {
        return new Uint8Array(0);
      }
    }
    return new Uint8Array(0);
  }

  /**
   * 从压缩包里取一个条目的字节。
   * @param bytes      包字节（空数组表示走本地文件分支）
   * @param entryName  包内路径；空串 = 取第一个符合 suffixes 的条目
   * @param suffixes   条目名前缀筛选（entryName 为空时才用）
   * @param localPath  本地包路径（bytes 为空时用）
   */
  private static zipEntryBytes(bytes: Uint8Array, entryName: string, suffixes: string[] | null,
    localPath: string = ''): Uint8Array {
    let path: string = localPath;
    if (path.length === 0) {
      if (bytes.length === 0) {
        return new Uint8Array(0);
      }
      // native 侧只认路径：把内存里的包落到缓存目录再解（书源的包一般几百 KB~几 MB）
      path = JsFileApi.saveToCache(`zip_${Date.now()}_${bytes.length}.zip`, bytes);
      if (path.length === 0) {
        return new Uint8Array(0);
      }
    }
    let name: string = entryName;
    if (name.length === 0) {
      name = ZipNative.firstEntryOf(path, suffixes === null ? ['.txt'] : suffixes);
    }
    if (name.length === 0) {
      return new Uint8Array(0);
    }
    return Codec.base64DecodeBytes(ZipNative.readEntryBase64(path, name));
  }

  /**
   * `java.unzipFile` 的解压目标目录：`<zip 所在目录>/<zip 文件名去扩展名>/`。
   * 上游解到临时目录并返回之；这里放在 zip 旁边，书源后续用 getTxtInFolder 读也直观。
   */
  private static unzipDestOf(zipPath: string): string {
    const path: string = zipPath.trim();
    if (path.length === 0) {
      return '';
    }
    const slash: number = path.lastIndexOf('/');
    const dir: string = slash >= 0 ? path.substring(0, slash) : '';
    let name: string = slash >= 0 ? path.substring(slash + 1) : path;
    const dot: number = name.lastIndexOf('.');
    if (dot > 0) {
      name = name.substring(0, dot);
    }
    if (name.length === 0) {
      name = 'unzip';
    }
    return dir.length === 0 ? name : `${dir}/${name}`;
  }

  /** 从 URL 里取文件名（去查询串；没有就用时间戳） */
  private static fileNameOfUrl(url: string): string {
    const noQuery: string = url.split('?')[0];
    const idx: number = noQuery.lastIndexOf('/');
    const name: string = idx >= 0 ? noQuery.substring(idx + 1) : '';
    if (name.length === 0) {
      return `js_${Date.now()}.bin`;
    }
    try {
      return decodeURIComponent(name);
    } catch (raw) {
      return name;
    }
  }

  /**
   * 登记一个"需要异步"的操作：
   *   · 没在重放模式（同步入口调用）→ 明确报错，提示改用异步入口；
   *   · 重放模式且缓存命中 → 直接返回上次算好的结果；
   *   · 重放模式未命中 → 抛 `JsAsyncPendingError`，由驱动层去真正执行。
   */
  private awaitAsync(kind: string, url: string, js: string, html: string,
    title: string, extra: string): JsValue {
    const op: JsAsyncOp = new JsAsyncOp(kind, url, js, html, title, extra);
    const cache: JsAsyncCache | null = this.asyncCache;
    if (cache === null) {
      throw new JsEvalError(
        `java.${kind}() 需要异步执行能力，但当前是同步求值入口。` +
        '请在规则解析里改用 AnalyzeRule.getStringAsync / getStringListAsync（异步入口），' +
        '或把这段规则改写成 @webJs（解析前由后台 WebView 预取）');
    }
    const hit: string | undefined = cache.get(op.key);
    if (hit !== undefined) {
      return JsValue.ofStr(hit);
    }
    throw new JsAsyncPendingError(op);
  }

  /** 重放模式下的 HTTP 缓存键（同一请求在一次规则求值里只真的发一次） */
  private httpCacheKey(method: string, url: string, headers: string[], body: string): string {
    return `http\u0001${method}\u0001${url}\u0001${headers.join(',')}\u0001${body}`;
  }

  /** 取规则引擎宿主；没有则抛错（不静默返回空串，免得书源悄悄拿到错值） */
  private requireHost(method: string): RuleHost {
    if (this.host === null) {
      throw new JsEvalError(`java.${method}() 需要规则引擎上下文，但当前未绑定`);
    }
    return this.host;
  }

  /** java.getString(rule[, content]) —— 在上游是 AnalyzeRule.getString */
  /**
   * java.queryTTF(spec) —— 解析字体，返回可传给 replaceFont 的 handle。
   *
   * spec 支持三种形态：
   *   · `data:font/ttf;base64,...` / 裸 base64 —— 页面内嵌字体（很多站点的做法）
   *   · http(s) 地址 —— 基准字体（上游书源的 `java.queryTTF("https://.../SourceHanSansCN.ttf")`）
   *     走注入的 HttpProvider.syncGetBytes（native 侧以 base64 回传，二进制不损坏）
   *   · 本地路径等其他形态 —— 解释器没有文件句柄，返回 null
   *
   * 解析失败返回 null，与上游一致：书源里 `if (f1 && f2)` 会跳过，
   * 不会把乱码当成功写进正文。
   */
  private javaQueryTtf(spec: JsValue | null): JsValue {
    const raw: string = spec === null ? '' : toJsString(spec).trim();
    if (raw.length === 0) {
      return JsValue.null();
    }
    // 缓存键用摘要：spec 可能是一整个 base64 字体（几百 KB），直接当 key 太占内存
    const specKey: string = ttfSpecKey(raw);
    const hit: string | undefined = TTF_HANDLE_BY_SPEC.get(specKey);
    if (hit !== undefined) {
      return makeTtfHandle(hit);
    }
    const bytes: Uint8Array | null = this.fontBytes(raw);
    if (bytes === null) {
      console.warn(`[java.queryTTF] 取不到字体字节（内嵌 base64/不支持的文件路径，`
        + `或远端字体请求失败），已按失败处理：${raw.substring(0, 64)}`);
      return JsValue.null();
    }
    let parsed: TtfParseResult;
    try {
      parsed = TtfDecoder.parse(bytes);
    } catch (e) {
      return JsValue.null();
    }
    if (!parsed.ok || parsed.decoder === null) {
      return JsValue.null();
    }
    ttfHandleSeq += 1;
    const key: string = `t${ttfHandleSeq}`;
    TTF_DECODERS.set(key, parsed.decoder);
    TTF_HANDLE_BY_SPEC.set(specKey, key);
    // 淘汰最旧（Map 保持插入顺序）：同时挂着的字体句柄不会超过 TTF_HANDLE_CAP 个
    if (TTF_DECODERS.size > TTF_HANDLE_CAP) {
      const oldest: string | undefined = TTF_DECODERS.keys().next().value;
      if (oldest !== undefined) {
        TTF_DECODERS.delete(oldest);
        TTF_HANDLE_BY_SPEC.forEach((v: string, k: string) => {
          if (v === oldest) {
            TTF_HANDLE_BY_SPEC.delete(k);
          }
        });
        TTF_MAPS.forEach((m: TtfDecodeMap, k: string) => {
          if (k.startsWith(oldest + '|') || k.endsWith('|' + oldest)) {
            TTF_MAPS.delete(k);
          }
        });
      }
    }
    return makeTtfHandle(key);
  }

  /**
   * spec → 字体字节。
   *
   * 内嵌 base64 / data:URI 就地解；http(s) 走注入的同步 HTTP（native 取原始字节）。
   * 不注入 HttpProvider 时（Node 单测 / 引擎未接线）远端字体返回 null ——
   * 明确降级，不返回空字体让上层误判。
   */
  private fontBytes(spec: string): Uint8Array | null {
    const b64: string = extractFontBase64(spec);
    if (b64.length > 0) {
      try {
        return TtfDecoder.base64ToBytes(b64);
      } catch (e) {
        return null;
      }
    }
    const lower: string = spec.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      const impl: HttpProvider | null = this.http;
      if (impl === null) {
        return null;
      }
      // 字体文件通常 0.3~8MB，给足超时（这是同步调用，超时到了就放弃）
      return impl.syncGetBytes(spec, [], 20000);
    }
    return null;
  }

  /**
   * java.replaceFont(text, errorTTF, correctTTF[, filter])
   *
   * 对齐上游 JsExtensions.replaceFont：拿「打乱字体」里每个码点的字形轮廓，
   * 去「基准字体」里反查同一轮廓对应的真实码点，逐个替换。
   *   · filter=true  → 轮廓不存在的字符**删掉**（站点常塞一堆占位符）
   *   · filter=false → 保留原样
   * 上游在任一 handle 为空时原样返回文本；这里保持一致（不要让缺字体把正文吃没）。
   *
   * keepUnmapped 与 filter 是反义：filter=true 时 keepUnmapped=false。
   */
  private javaReplaceFont(args: JsValue[]): JsValue {
    const text: string = args.length > 0 ? toJsString(args[0]) : '';
    if (text.length === 0) {
      return JsValue.ofStr('');
    }
    const errKey: string = ttfKeyOf(args.length > 1 ? args[1] : null);
    const refKey: string = ttfKeyOf(args.length > 2 ? args[2] : null);
    if (errKey.length === 0 || refKey.length === 0) {
      return JsValue.ofStr(text);
    }
    const filter: boolean = args.length > 3 ? isTruthy(args[3]) : false;
    const mapKey: string = errKey + '|' + refKey;
    let map: TtfDecodeMap | undefined = TTF_MAPS.get(mapKey);
    if (map === undefined) {
      const errDecoder: TtfDecoder | undefined = TTF_DECODERS.get(errKey);
      const refDecoder: TtfDecoder | undefined = TTF_DECODERS.get(refKey);
      if (errDecoder === undefined || refDecoder === undefined) {
        return JsValue.ofStr(text);
      }
      let built: TtfDecodeMap | null = null;
      try {
        built = errDecoder.buildDecodeMap(refDecoder, false);
      } catch (e) {
        built = null;
      }
      if (built === null || built.size() === 0) {
        return JsValue.ofStr(text);
      }
      TTF_MAPS.set(mapKey, built);
      map = built;
    }
    try {
      return JsValue.ofStr(map.decodeText(text, !filter));
    } catch (e) {
      return JsValue.ofStr(text);
    }
  }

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

  /**
   * java.put(key, value) —— 返回 value。
   *
   * 存不下不算错：上游 AnalyzeUrl.put 在搜索场景（无 book/chapter）本来就什么都不做，
   * 但照样返回 value。所以这里 host 缺失时退到共享表，再不行就静默返回，
   * 绝不抛错 —— 抛错会把整段书源 JS 打成空结果。
   */
  private javaPut(args: JsValue[]): JsValue {
    const key: string = args.length > 0 ? toJsString(args[0]) : '';
    const value: string = args.length > 1 ? toJsString(args[1]) : '';
    if (this.host !== null) {
      return JsValue.ofStr(this.host.hostPut(key, value));
    }
    if (this.sharedVars !== null) {
      this.sharedVars.set(key, value);
    }
    return JsValue.ofStr(value);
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
    // 重放模式下 HTTP 也走缓存：否则一个含 webView 的规则重放 3 次就会请求 3 次
    if (this.asyncCache !== null) {
      const cacheKey: string = this.httpCacheKey('GET', url, [], '');
      const cached: string | undefined = this.asyncCache.get(cacheKey);
      if (cached !== undefined) {
        return JsValue.ofStr(cached);
      }
      const fresh: JsValue = this.javaHttpGetUncached(args);
      this.asyncCache.put(cacheKey, toJsString(fresh));
      return fresh;
    }
    return this.javaHttpGetUncached(args);
  }

  /** javaHttpGet 的真实实现（缓存层在外面） */
  private javaHttpGetUncached(args: JsValue[]): JsValue {
    const url: string = args.length > 0 ? toJsString(args[0]) : '';
    if (url.length === 0) {
      return JsValue.ofStr('');
    }
    let timeoutMs: number = SYNC_HTTP_TIMEOUT_MS;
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
    // 重放模式：POST 也缓存（同 URL+body 只发一次）
    if (this.asyncCache !== null && url.length > 0) {
      const body: string = args.length > 1 ? toJsString(args[1]) : '';
      const cacheKey: string = this.httpCacheKey('POST', url, [], body);
      const cached: string | undefined = this.asyncCache.get(cacheKey);
      if (cached !== undefined) {
        return JsValue.ofStr(cached);
      }
      const fresh: JsValue = this.javaHttpPostUncached(args);
      this.asyncCache.put(cacheKey, toJsString(fresh));
      return fresh;
    }
    return this.javaHttpPostUncached(args);
  }

  /** javaHttpPost 的真实实现（缓存层在外面） */
  private javaHttpPostUncached(args: JsValue[]): JsValue {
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
    const left: number = this.syncHttpBudgetLeft(url);
    if (left <= 0) {
      return JsValue.ofStr('');
    }
    return JsValue.ofStr(impl.syncPost(url, body, headers, Math.min(SYNC_HTTP_TIMEOUT_MS, left)));
  }

  /**
   * 本次求值还剩多少同步 HTTP 预算（ms）。
   *
   * 返回 <= 0 表示预算已耗尽：调用方必须立刻降级（返回空串），
   * 不能再发请求 —— 主线程已经连续阻塞太久，再等一次就会被系统判死。
   */
  private syncHttpBudgetLeft(url: string): number {
    const used: number = Date.now() - this.httpEvalStartedAt;
    const left: number = SYNC_HTTP_EVAL_BUDGET_MS - used;
    if (left <= 0 && !this.httpBudgetWarned) {
      this.httpBudgetWarned = true;
      console.warn(`[java.ajax] 本次求值的同步请求已累计 ${used}ms（预算 ${SYNC_HTTP_EVAL_BUDGET_MS}ms），` +
        `后续请求跳过：${url}`);
    }
    return left;
  }

  /** java.ajaxAll(urls) —— 并发语义在同步解释器里退化为顺序请求，结果顺序一致 */
  private javaAjaxAll(args: JsValue[]): JsValue {
    const out: JsValue[] = [];
    if (args.length > 0 && args[0].type === JsType.ARRAY) {
      for (let i: number = 0; i < args[0].arr.length; i++) {
        out.push(JsValue.ofStr(this.httpGetRaw(toJsString(args[0].arr[i]), [], SYNC_HTTP_TIMEOUT_MS)));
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
    // 单次请求 4s 之外还要卡「本次求值累计 4s」：一个源连发多个 ajax 时，
    // 逐个 4s 叠加会让主线程连续阻塞超过系统的 6s THREAD_BLOCK 阈值。
    const left: number = this.syncHttpBudgetLeft(url);
    if (left <= 0) {
      return '';
    }
    const text: string = impl.syncGet(url, headers, Math.min(timeoutMs, left));
    // 失败日志由 SyncHttpProvider（单例）去重记录；这里不再重复 console.warn，
    // 否则每个 item 一条同步落盘日志会占满主线程。
    return text;
  }

  // ═════════════ java.createSymmetricCrypto 返回的句柄 ═════════════

  /** 解析 "@crypto|transformation|key|iv" */
  private parseHandle(native: string): string[] {
    const parts: string[] = native.split('|');
    const out: string[] = [];
    for (let i: number = 1; i < parts.length; i++) {
      out.push(parts[i]);
    }
    return out;
  }

  /** 从 transformation（如 AES/CBC/PKCS5Padding）取出算法与模式 */
  private splitTransformation(t: string): string[] {
    const parts: string[] = t.split('/');
    const algo: string = parts.length > 0 ? parts[0].toUpperCase() : 'AES';
    const mode: string = parts.length > 1 ? parts[1].toUpperCase() : '';
    const out: string[] = [];
    out.push(algo);
    out.push(mode);
    return out;
  }

  /**
   * 对称加解密的句柄方法：
   *   decrypt(data) → 字节数组
   *   decryptStr(data) → 文本
   *   encrypt(data) → 字节数组
   *   encryptBase64(data) / encryptHex(data) → 字符串
   */
  private callCryptoHandle(native: string, method: string, args: JsValue[]): JsValue {
    const params: string[] = this.parseHandle(native);
    const transformation: string = params.length > 0 ? params[0] : 'AES';
    const key: string = params.length > 1 ? params[1] : '';
    const iv: string = params.length > 2 ? params[2] : '';
    const tm: string[] = this.splitTransformation(transformation);
    const algo: string = tm[0];
    const mode: string = tm[1];
    const data: string = args.length > 0 ? toJsString(args[0]) : '';
    const isDes: boolean = algo === 'DES' || algo === 'DESEDE' || algo === '3DES';

    try {
      if (method === 'decrypt' || method === 'decryptStr') {
        const bytes: Uint8Array = isDes
          ? Crypto.desDecryptBytes(hexOrBase64ToBytes(data), key, mode, iv)
          : Crypto.aesDecryptToBytes(data, key, mode, iv);
        if (method === 'decryptStr') {
          return JsValue.ofStr(Codec.utf8String(bytes));
        }
        return bytesToJsArray(bytes);
      }
      if (method === 'encrypt') {
        const bytes: Uint8Array = isDes
          ? Crypto.desEncryptBytes(data, key, mode, iv)
          : Crypto.aesEncryptBytes(data, key, mode, iv);
        return bytesToJsArray(bytes);
      }
      if (method === 'encryptBase64') {
        const bytes: Uint8Array = isDes
          ? Crypto.desEncryptBytes(data, key, mode, iv)
          : Crypto.aesEncryptBytes(data, key, mode, iv);
        return JsValue.ofStr(Codec.base64EncodeBytes(bytes));
      }
      if (method === 'encryptHex') {
        const bytes: Uint8Array = isDes
          ? Crypto.desEncryptBytes(data, key, mode, iv)
          : Crypto.aesEncryptBytes(data, key, mode, iv);
        return JsValue.ofStr(Codec.toHex(bytes));
      }
      if (method === 'getSecretKey' || method === 'toString') {
        return JsValue.ofStr(`SymmetricCrypto(${transformation})`);
      }
    } catch (e) {
      throw new JsEvalError(`java.createSymmetricCrypto(...).${method}() 失败：${(e as Error).message}`);
    }
    throw new JsEvalError(`SymmetricCrypto 不支持的方法：${method}()`);
  }

  /** 非对称加密句柄（RSA）：公钥加密 / 私钥解密 */
  private callAsymHandle(native: string, method: string, args: JsValue[]): JsValue {
    const params: string[] = this.parseHandle(native);
    const transformation: string = params.length > 0 ? params[0] : 'RSA';
    const data: string = args.length > 0 ? toJsString(args[0]) : '';
    const keyPem: string = args.length > 1 ? toJsString(args[1]) : '';
    try {
      if (method === 'decryptStr' || method === 'decrypt') {
        const bytes: Uint8Array = Crypto.rsaDecryptBytes(hexOrBase64ToBytes(data), keyPem);
        return method === 'decryptStr' ? JsValue.ofStr(Codec.utf8String(bytes)) : bytesToJsArray(bytes);
      }
      if (method === 'encrypt' || method === 'encryptBase64' || method === 'encryptHex') {
        const bytes: Uint8Array = Crypto.rsaEncryptBytes(data, keyPem);
        if (method === 'encryptBase64') {
          return JsValue.ofStr(Codec.base64EncodeBytes(bytes));
        }
        if (method === 'encryptHex') {
          return JsValue.ofStr(Codec.toHex(bytes));
        }
        return bytesToJsArray(bytes);
      }
    } catch (e) {
      throw new JsEvalError(`java.createAsymmetricCrypto(${transformation}).${method}() 失败：${(e as Error).message}`);
    }
    throw new JsEvalError(`AsymmetricCrypto 不支持的方法：${method}()`);
  }

  /** 签名句柄（createSign）：digest / sign 系列 */
  private callSignHandle(native: string, method: string, args: JsValue[]): JsValue {
    const params: string[] = this.parseHandle(native);
    const algorithm: string = params.length > 0 ? params[0] : 'MD5';
    const data: string = args.length > 0 ? toJsString(args[0]) : '';
    const upper: boolean = args.length > 1 && args[1].type === JsType.BOOLEAN && args[1].bool;
    try {
      if (method === 'digestHex' || method === 'digest') {
        const hex: string = Crypto.digestHex(algorithm, data, upper);
        return JsValue.ofStr(hex);
      }
    } catch (e) {
      throw new JsEvalError(`java.createSign(${algorithm}).${method}() 失败：${(e as Error).message}`);
    }
    throw new JsEvalError(`Sign 不支持的方法：${method}()`);
  }

  /**
   * java.get(key) —— 取不到返回空串（上游 `?: ""`）。
   *
   * 不抛错的原因同上：书源里 java.get 常出现在过滤条件里，
   * 抛错会让整个 bookList 求值失败；返回空串至少语义与上游一致。
   */
  private javaGet(args: JsValue[]): JsValue {
    const key: string = args.length > 0 ? toJsString(args[0]) : '';
    if (this.host !== null) {
      return JsValue.ofStr(this.host.hostGet(key));
    }
    if (this.sharedVars !== null) {
      const v: string | undefined = this.sharedVars.get(key);
      return JsValue.ofStr(v === undefined ? '' : v);
    }
    return JsValue.ofStr('');
  }
}

/** Uint8Array → JS 数组（对应上游返回 ByteArray） */
function bytesToJsArray(bytes: Uint8Array): JsValue {
  const arr: JsValue[] = [];
  for (let i: number = 0; i < bytes.length; i++) {
    arr.push(JsValue.ofNum(bytes[i]));
  }
  return JsValue.ofArray(arr);
}

/** 加解密入参可能是 hex 也可能是 base64，先按 hex 试，失败按 base64 */
function hexOrBase64ToBytes(text: string): Uint8Array {
  const t: string = text === null || text === undefined ? '' : text.trim();
  if (t.length > 0 && t.length % 2 === 0 && /^[0-9a-fA-F]+$/.test(t)) {
    return hexToBytes(t);
  }
  return Codec.base64DecodeBytes(t);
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

/**
 * 结构化结果串：数组/对象输出 JSON 文本，其余同 toResultString。
 *
 * 为什么需要：按 JS 语义 `String([{a:1}])` 是 "[object Object]"，数据全丢。
 * 规则引擎取列表时（bookList 常写成 `<js>...Json</js>` 返回数组）必须拿到结构，
 * 所以这里对数组/对象走 JSON 序列化，让调用方能 JSON.parse 回来。
 */
function toStructuredString(v: JsValue): string {
  if (v.type === JsType.ARRAY || v.type === JsType.OBJECT) {
    // 数组里全是「单值」时仍按 JS 语义给拼接串（书源常用 <js> 拼行文本）
    if (v.type === JsType.ARRAY && !arrayHasStructured(v.arr)) {
      return toResultString(v);
    }
    return jsonStringify(v, 0);
  }
  return toResultString(v);
}

/** 数组里是否含对象/数组元素（含则必须 JSON 化，否则拼串会丢数据） */
function arrayHasStructured(arr: JsValue[]): boolean {
  for (let i = 0; i < arr.length; i++) {
    const t: JsType = arr[i].type;
    if (t === JsType.ARRAY || t === JsType.OBJECT) {
      return true;
    }
  }
  return false;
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
/**
 * 需要按「对象」而不是「字符串」注入作用域的绑定名。
 *
 * 依据上游 AnalyzeRule.evalJS 的 bindings：source / book / chapter 都是对象，
 * title / nextChapterUrl 之类仍是字符串，所以不在此列。
 */
const OBJECT_BINDING_KEYS: string[] = ['source', 'book', 'chapter', 'rssArticle'];

/** 文本是否形如 JSON 对象/数组（用于决定要不要还原成对象） */
function isJsonObjectText(text: string): boolean {
  if (text === null || text === undefined) {
    return false;
  }
  const t: string = text.trim();
  if (t.length < 2) {
    return false;
  }
  const first: string = t.charAt(0);
  if (first !== '{' && first !== '[') {
    return false;
  }
  return t.charAt(t.length - 1) === '}' || t.charAt(t.length - 1) === ']';
}

export function evalJsSync(script: string, bindings: Map<string, string>,
  host: RuleHost | null = null, http: HttpProvider | null = null,
  sharedVars: Map<string, string> | null = null,
  asyncCache: JsAsyncCache | null = null): string {
  const interp: JsInterp = new JsInterp();
  interp.setHost(host);
  interp.setHttpProvider(http);
  interp.setSharedVars(sharedVars);
  interp.setAsyncCache(asyncCache);
  return interp.run(script, bindings);
}

/**
 * 结构化求值：数组/对象结果以 JSON 文本返回。
 *
 * 规则引擎取「元素列表」时用这个 —— bookList 写成 `<js>...Json</js>` 返回数组时，
 * 普通 evalJsSync 会把结果压成 "[object Object],[object Object]"（JS 语义如此），
 * 元素信息就没了。
 */
export function evalJsStructuredSync(script: string, bindings: Map<string, string>,
  host: RuleHost | null = null, http: HttpProvider | null = null,
  sharedVars: Map<string, string> | null = null,
  asyncCache: JsAsyncCache | null = null): string {
  const interp: JsInterp = new JsInterp();
  interp.setHost(host);
  interp.setHttpProvider(http);
  interp.setSharedVars(sharedVars);
  interp.setAsyncCache(asyncCache);
  return interp.run(script, bindings, true);
}
