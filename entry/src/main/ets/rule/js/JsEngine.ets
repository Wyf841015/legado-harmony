/**
 * J1 JS 引擎骨架：ArkWeb 常驻 Web 组件 + **同步** JavaScriptProxy 桥接。
 *
 * 设计依据：docs/P2.6-js-engine-design.md
 *   WebviewController.registerJavaScriptProxy(jsObject, name, methodList, asyncMethodList?, permission?)
 *   · methodList      —— 同步方法，**可以返回值**；书源 JS 的 `var s = java.md5Encode('a')` 要的就是这个
 *   · asyncMethodList —— 异步方法，拿不到返回值
 *   · 声明注释还写明：注册进去的对象**要重新加载页面才对 JS 可见**，
 *     所以本类的约定是「页面开始加载前注册」（UI 层在 onControllerAttached 里调 registerBridge），
 *     真在页面加载完成后才注册的话，用 refreshPage() 补一次刷新。
 *
 * 生命周期（与 WebviewController 的 17100001 约束对应）：
 *   attach(controller)  ← UI 层持有 Web 组件的 controller 后立刻绑定
 *   registerBridge()    ← 同一时机调用，把 JavaBridge 的 17 个同步方法注册成 window.java
 *   eval / call         ← 后台书源任务随时调用
 *   detach()            ← 页面销毁前调用（内部会 deleteJavaScriptRegister，避免 proxy 泄漏）
 * 未 attach 时 eval/call 不抛异常，返回 "[JsEngine] ..." 开头的可读错误串（见 JS_ERROR_PREFIX）。
 *
 * eval 语义对齐 legado：AnalyzeRule.evalJS 走的是 RhinoScriptEngine.compile(jsStr).eval(scope)，
 * 也就是**脚本完成值**（Script completion value），不是函数返回值。所以这里用**间接 eval**
 * 执行脚本、取完成值：
 *   · `java.base64Decode(html)`        → 表达式，完成值就是结果 ✔
 *   · `var x = 1; x + 1`              → 完成值 2 ✔
 *   · 间接 eval 在全局作用域执行，var 落到 window 上 → 变量跨 eval 保留（与 legado 共享 scope 一致）
 *   · 顶层 `return` 在 Script 里是语法错误（legado 里同样报错），需要写 IIFE 或表达式
 *
 * 与 Kotlin 侧的差异：
 *   ① 超时：runJavaScript 卡住时 ArkTS 侧没有中断手段（页面 JS 死循环不响应），
 *      所以这里是**放弃等待**而不是真的杀死脚本：超时后 eval 立即返回错误串，
 *      迟到的结果被丢弃。诚实说明：卡死的那个 Web 页面仍然占用着渲染线程，只能靠 refresh() 恢复。
 *   ② 返回值统一成 string（runJavaScript 的声明就是 Promise<string>），
 *      所以 17 个桥接方法的返回值在 JS 侧拿到后再过一层 String()。
 *      legado 的 java.ajax() 返回 String、java.log() 返回原值，这一点两边一致。
 *   ③ 变量注入：legado 每次 eval 都注入 java/cookie/result/baseUrl/title/src 等 bindings，
 *      那是 analyze 层（J3）的职责，不在 J1。这里只提供 define(name, valueJson)，
 *      让上层能往全局作用域塞变量（间接 eval 的全局作用域与它共享）。
 */
import { webview } from '@kit.ArkWeb';
import { BusinessError } from '@kit.BasicServicesKit';
import { JavaBridge, SYNC_METHOD_NAMES } from './JavaBridge';

/** 桥接对象在 JS 侧的全局名：书源里写的 java.xxx() 就是它 */
export const BRIDGE_NAME: string = 'java';

/** eval / call 的默认超时（毫秒） */
export const DEFAULT_EVAL_TIMEOUT_MS: number = 5000;

/** 返回值里出现这个前缀，说明是引擎侧的错误串而不是脚本结果 */
export const JS_ERROR_PREFIX: string = '[JsEngine] ';

/** 超时哨兵：Promise.race 用它判断是「真结果」还是「等超时了」 */
const TIMEOUT_SENTINEL: string = '\u0000JSENGINE_TIMEOUT\u0000';

/** 自检结果里字段之间的分隔符（\u0001 不会出现在正常文本里） */
const FIELD_SEP: string = '\u0001';

/** 自检预期值 */
const EXPECT_MD5_ABC: string = '900150983cd24fb0d6963f7d28e17f72';
const EXPECT_MD5_16_ABC: string = '3cd24fb0d6963f7d';
const EXPECT_BASE64_LEGADO: string = 'bGVnYWRv';
/** 自检用的固定时间戳（2023-11-14T22:13:20Z），只校验格式非空，不校验时区 */
const SELFTEST_MILLIS: number = 1700000000000;

const LOG_TAG: string = '[JsEngine]';

/** 引擎错误：带 code，便于调用方区分「没绑定 / 超时 / 脚本错」 */
export class JsEngineError extends Error {
  /** NOT_ATTACHED / EMPTY_SCRIPT / TIMEOUT / RUN_FAILED / BAD_METHOD / BAD_ARGS */
  readonly code: string;

  constructor(code: string, message: string) {
    super(message);
    this.name = 'JsEngineError';
    this.code = code;
  }
}

/** J1 闭环自检结果：桥接对象是否可见 + 每个方法是否返回预期值 */
export class JsSelfTestResult {
  /** UI 层已 attach */
  attached: boolean = false;
  /** 已注册 window.java */
  registered: boolean = false;
  /** 页面里能访问到 java 对象 */
  bridgeVisible: boolean = false;
  md5Ok: boolean = false;
  md5_16Ok: boolean = false;
  base64Ok: boolean = false;
  uuidOk: boolean = false;
  timeFormatOk: boolean = false;
  /** 实际拿到的值（uuid / timeFormat 原样，便于贴日志） */
  md5Value: string = '';
  uuidValue: string = '';
  timeFormatValue: string = '';
  /** 失败原因；空串表示没出错 */
  error: string = '';

  /** 全部通过 */
  passed(): boolean {
    return this.attached && this.registered && this.bridgeVisible
      && this.md5Ok && this.md5_16Ok && this.base64Ok && this.uuidOk && this.timeFormatOk;
  }

  /** 给日志用的一行摘要 */
  describe(): string {
    if (this.error.length > 0) {
      return `自检失败: ${this.error}`;
    }
    return `attached=${this.attached} registered=${this.registered} visible=${this.bridgeVisible} `
      + `md5=${this.md5Ok} md5_16=${this.md5_16Ok} base64=${this.base64Ok} `
      + `uuid=${this.uuidOk} timeFormat=${this.timeFormatOk}`;
  }
}

/**
 * JS 引擎单例。
 * controller 由 UI 层传入（ArkWeb 的 controller 必须绑定真实 Web 组件，不能凭空 new 了就用）。
 */
export class JsEngine {
  private static instance: JsEngine | null = null;

  private controller: webview.WebviewController | null = null;
  /** proxy 注册的那个对象实例（必须是同一个实例，方法名见 SYNC_METHOD_NAMES） */
  private bridge: JavaBridge = new JavaBridge();
  private registered: boolean = false;
  private timeoutMs: number = DEFAULT_EVAL_TIMEOUT_MS;
  private evalCount: number = 0;

  private constructor() {
  }

  static getInstance(): JsEngine {
    let inst: JsEngine | null = JsEngine.instance;
    if (inst === null) {
      inst = new JsEngine();
      JsEngine.instance = inst;
    }
    return inst;
  }

  // ────────────────────────── 绑定 / 注册 ──────────────────────────

  /** 绑定 Web 组件的 controller；换组件时重新调一次即可 */
  attach(controller: webview.WebviewController): void {
    this.controller = controller;
    this.registered = false;
    console.info(`${LOG_TAG} 已绑定 Web 组件（待注册桥接）`);
  }

  /**
   * 注册 window.java。**在页面开始加载前调用**（onControllerAttached），
   * 页面加载完才注册的话需要 refreshPage()。
   *
   * asyncMethodList 传空数组、permission 传空串都是刻意的：声明里写明「显式传 undefined/null
   * 会抛 401」，空数组表示「没有异步方法」，空串表示「不限制来源」（默认值语义）。
   */
  registerBridge(): boolean {
    const ctl: webview.WebviewController | null = this.controller;
    if (ctl === null) {
      console.warn(`${LOG_TAG} registerBridge 失败：还没有 attach controller`);
      return false;
    }
    try {
      ctl.registerJavaScriptProxy(this.bridge, BRIDGE_NAME, SYNC_METHOD_NAMES, [], '');
      this.registered = true;
      console.info(`${LOG_TAG} 已注册 ${SYNC_METHOD_NAMES.length} 个同步方法 → window.${BRIDGE_NAME}`);
      return true;
    } catch (e) {
      this.registered = false;
      console.error(`${LOG_TAG} registerBridge 失败: ${JsEngine.describe(e)}`);
      return false;
    }
  }

  /** 撤销注册（页面销毁前调；内部同时把 controller 置空） */
  unregisterBridge(): void {
    const ctl: webview.WebviewController | null = this.controller;
    if (ctl === null || !this.registered) {
      this.registered = false;
      return;
    }
    try {
      ctl.deleteJavaScriptRegister(BRIDGE_NAME);
    } catch (e) {
      // 17100008（对象不存在）/ 17100001（组件已销毁）都不影响后续流程
      console.warn(`${LOG_TAG} deleteJavaScriptRegister: ${JsEngine.describe(e)}`);
    }
    this.registered = false;
  }

  /** 重载页面：注册晚于首次加载、或页面 JS 卡死时用 */
  refreshPage(): boolean {
    const ctl: webview.WebviewController | null = this.controller;
    if (ctl === null) {
      return false;
    }
    try {
      ctl.refresh();
      return true;
    } catch (e) {
      console.error(`${LOG_TAG} refresh 失败: ${JsEngine.describe(e)}`);
      return false;
    }
  }

  /** 解绑：撤销 proxy 并把 controller 置空（之后 eval 返回 NOT_ATTACHED） */
  detach(): void {
    this.unregisterBridge();
    this.controller = null;
    console.info(`${LOG_TAG} 已解绑 Web 组件`);
  }

  /** controller 已绑定且 proxy 已注册 */
  isReady(): boolean {
    return this.controller !== null && this.registered;
  }

  /** 只判断有没有绑定（页面还没加载完也应返回 true） */
  isAttached(): boolean {
    return this.controller !== null;
  }

  /** 改默认超时（毫秒）；<= 0 不生效 */
  setDefaultTimeout(timeoutMs: number): void {
    if (timeoutMs > 0) {
      this.timeoutMs = timeoutMs;
    }
  }

  getDefaultTimeout(): number {
    return this.timeoutMs;
  }

  // ────────────────────────── 执行 ──────────────────────────

  /**
   * 执行脚本并返回结果字符串。
   * 不抛异常：未绑定 / 超时 / runJavaScript 报错都折成 "[JsEngine] ..." 开头的串，
   * 调用方用 isErrorResult() 判断。要区分错误码请用 evalStrict()。
   */
  async eval(script: string): Promise<string> {
    try {
      return await this.evalStrict(script);
    } catch (e) {
      return JsEngine.toErrorText(e);
    }
  }

  /**
   * 执行脚本，失败抛 JsEngineError。
   * 脚本按 legado 的语义执行（Script 完成值），见文件头说明。
   */
  async evalStrict(script: string, timeoutMs?: number): Promise<string> {
    const ctl: webview.WebviewController | null = this.controller;
    if (ctl === null) {
      throw new JsEngineError('NOT_ATTACHED',
        '还没有绑定 Web 组件：UI 层需先 JsEngine.getInstance().attach(controller)');
    }
    if (script === null || script === undefined || script.trim().length === 0) {
      throw new JsEngineError('EMPTY_SCRIPT', '脚本为空');
    }
    const budget: number = (timeoutMs !== undefined && timeoutMs > 0) ? timeoutMs : this.timeoutMs;
    this.evalCount++;
    const seq: number = this.evalCount;
    const wrapped: string = JsEngine.wrapScript(script);
    let timer: number = -1;
    try {
      const running: Promise<string> = ctl.runJavaScript(wrapped);
      // 超时守卫：ArkTS 侧无法中断页面 JS，只能放弃等待（差异①）
      const guard: Promise<string> = new Promise<string>((resolve: (value: string) => void) => {
        timer = setTimeout(() => {
          resolve(TIMEOUT_SENTINEL);
        }, budget);
      });
      const out: string = await Promise.race<string>([running, guard]);
      if (out === TIMEOUT_SENTINEL) {
        // 卡死的页面不主动重建会让后续所有 eval 连续超时（P1）。
        // 立即 refresh 一次让下一条脚本有干净页面可用；失败只记日志不掩盖 TIMEOUT。
        const refreshed: boolean = this.refreshPage();
        throw new JsEngineError('TIMEOUT',
          `执行超时 ${budget}ms（#${seq}）；已自动 reload=${refreshed}，若仍卡死需 detach 后重新 attach`);
      }
      return out;
    } catch (e) {
      if (e instanceof JsEngineError) {
        throw e;
      }
      throw new JsEngineError('RUN_FAILED', `runJavaScript 失败（#${seq}）: ${JsEngine.describe(e)}`);
    } finally {
      if (timer !== -1) {
        clearTimeout(timer);
      }
    }
  }

  /**
   * 便捷入口：调 JavaBridge 的一个同步方法。
   * argsJson 是**位置参数组成的 JSON 数组**，例如 `["abc"]`、`[1700000000000,"yyyy-MM-dd",8]`、`[]`。
   * 未知方法名 / 非法参数直接返回错误串（不拼接进脚本，避免注入）。
   */
  async call(method: string, argsJson: string, timeoutMs?: number): Promise<string> {
    try {
      return await this.callStrict(method, argsJson, timeoutMs);
    } catch (e) {
      return JsEngine.toErrorText(e);
    }
  }

  /** 同 call，失败抛 JsEngineError */
  async callStrict(method: string, argsJson: string, timeoutMs?: number): Promise<string> {
    const name: string = (method === null || method === undefined) ? '' : method.trim();
    if (SYNC_METHOD_NAMES.indexOf(name) < 0) {
      throw new JsEngineError('BAD_METHOD', `未知桥接方法: "${name}"（可用方法见 SYNC_METHOD_NAMES）`);
    }
    const args: string = (argsJson === null || argsJson === undefined || argsJson.trim().length === 0)
      ? '[]' : argsJson.trim();
    const body: string = JsEngine.argsBody(args);
    // 表达式脚本：完成值就是方法返回值（JavaBridge 的返回值都是原始类型）
    const script: string = `${BRIDGE_NAME}.${name}(${body})`;
    return this.evalStrict(script, timeoutMs);
  }

  /**
   * 往页面全局作用域塞一个变量（legado 的 bindings 注入位；J1 只提供机制）。
   * valueJson 必须是合法 JSON；name 必须是合法标识符。
   * 注意：间接 eval 的全局作用域与它共享，所以 `define('result', '"abc"')` 之后
   * 脚本里就能直接用 result。
   */
  async define(name: string, valueJson: string): Promise<boolean> {
    const key: string = (name === null || name === undefined) ? '' : name.trim();
    if (!/^[A-Za-z_$][A-Za-z0-9_$]*$/.test(key)) {
      console.warn(`${LOG_TAG} define 拒绝非法变量名: "${key}"`);
      return false;
    }
    const json: string = (valueJson === null || valueJson === undefined || valueJson.trim().length === 0)
      ? 'null' : valueJson.trim();
    const script: string = `(function(){ var v = ${json}; window.${key} = v; return 'ok'; })()`;
    const out: string = await this.eval(script);
    if (JsEngine.isErrorResult(out)) {
      console.warn(`${LOG_TAG} define(${key}) 失败: ${out}`);
      return false;
    }
    return true;
  }

  // ────────────────────────── 自检 ──────────────────────────

  /**
   * J1 闭环自检：证明「隐藏 Web 组件 → 同步 proxy → java.xxx() 同步拿返回值」这条链通了。
   * 产物是 JsSelfTestResult，可直接打日志或显示在调试页。
   */
  async selfTest(): Promise<JsSelfTestResult> {
    const result: JsSelfTestResult = new JsSelfTestResult();
    result.attached = this.isAttached();
    result.registered = this.registered;
    if (!result.attached) {
      result.error = 'WEB_NOT_ATTACHED: 页面还没挂 Web 组件（见 rule/js/jsrt.ets）';
      return result;
    }
    const raw: string = await this.eval(JsEngine.selfTestScript());
    if (JsEngine.isErrorResult(raw)) {
      result.error = raw;
      return result;
    }
    const parts: string[] = raw.split(FIELD_SEP);
    if (parts.length < 2 || parts[0] !== 'OK') {
      // 页面里没有 java 对象（或调用直接异常）
      result.bridgeVisible = false;
      result.error = raw.length > 0 ? raw : 'BRIDGE_MISSING: window.java 不存在，检查 registerBridge 与页面重载';
      return result;
    }
    result.bridgeVisible = true;
    result.md5Value = JsEngine.fieldAt(parts, 1);
    result.uuidValue = JsEngine.fieldAt(parts, 4);
    result.timeFormatValue = JsEngine.fieldAt(parts, 5);
    result.md5Ok = result.md5Value === EXPECT_MD5_ABC;
    result.md5_16Ok = JsEngine.fieldAt(parts, 2) === EXPECT_MD5_16_ABC;
    result.base64Ok = JsEngine.fieldAt(parts, 3) === EXPECT_BASE64_LEGADO;
    result.uuidOk = result.uuidValue.length === 36;
    result.timeFormatOk = result.timeFormatValue.length > 0;
    if (!result.passed()) {
      result.error = 'VALUE_MISMATCH: ' + result.describe();
    }
    return result;
  }

  /** 自检脚本（单个 IIFE 表达式，完成值即结果串，见文件头 eval 语义说明） */
  private static selfTestScript(): string {
    return '(function () {'
      + '  if (typeof java === "undefined" || java === null) { return "MISSING"; }'
      + '  try {'
      + '    return "OK" + "\\u0001"'
      + '      + java.md5Encode("abc") + "\\u0001"'
      + '      + java.md5Encode16("abc") + "\\u0001"'
      + '      + java.base64Encode("legado") + "\\u0001"'
      + '      + java.randomUUID() + "\\u0001"'
      + '      + java.timeFormat(' + SELFTEST_MILLIS.toString() + ') + "\\u0001";'
      + '  } catch (e) {'
      + '    return "ERR" + "\\u0001" + ((e && e.message) ? e.message : String(e));'
      + '  }'
      + '})()';
  }

  // ────────────────────────── 内部 ──────────────────────────

  /** 返回值是不是引擎错误串 */
  static isErrorResult(text: string): boolean {
    return text.startsWith(JS_ERROR_PREFIX);
  }

  /**
   * 包一层 try/catch + 间接 eval 的脚本。
   * 页面侧执行结果永远是字符串：脚本结果、'' 或 "[JsEngine] JS_ERROR: ..."。
   */
  private static wrapScript(script: string): string {
    const lines: string[] = [
      '(function () {',
      '  try {',
      '    var __jsengine_src = ' + JsEngine.quoteJsString(script) + ';',
      '    var __jsengine_r = (0, eval)(__jsengine_src);',
      '    if (__jsengine_r === undefined || __jsengine_r === null) { return ""; }',
      '    return (typeof __jsengine_r === "string") ? __jsengine_r : String(__jsengine_r);',
      '  } catch (e) {',
      '    return "' + JS_ERROR_PREFIX + 'JS_ERROR: " + ((e && e.message) ? e.message : String(e));',
      '  }',
      '})()',
    ];
    return lines.join('\n');
  }

  /** 字符串 → JS 字符串字面量（JSON 转义在所有 JS 引擎里都合法） */
  private static quoteJsString(text: string): string {
    const quoted: ESObject = JSON.stringify(text) as ESObject;
    return typeof quoted === 'string' ? quoted as string : '""';
  }

  /** 校验 argsJson 是「原始值数组」并返回括号内的实参文本 */
  private static argsBody(argsJson: string): string {
    let parsed: ESObject = null;
    try {
      parsed = JSON.parse(argsJson) as ESObject;
    } catch (e) {
      throw new JsEngineError('BAD_ARGS', `argsJson 不是合法 JSON: ${JsEngine.describe(e)}`);
    }
    if (!Array.isArray(parsed)) {
      throw new JsEngineError('BAD_ARGS', 'argsJson 必须是 JSON 数组（位置参数）');
    }
    const items: ESObject[] = parsed as ESObject[];
    for (let i = 0; i < items.length; i++) {
      const item: ESObject = items[i];
      const kind: string = typeof item;
      if (kind === 'function') {
        throw new JsEngineError('BAD_ARGS', `第 ${i + 1} 个参数是 function：桥接只接受原始值/数组/字典`);
      }
      if (kind === 'object' && !Array.isArray(item)) {
        throw new JsEngineError('BAD_ARGS', `第 ${i + 1} 个参数是对象：桥接只接受原始值/数组`);
      }
    }
    return argsJson.substring(1, argsJson.length - 1);
  }

  /** 从自检结果数组里安全取第 n 项 */
  private static fieldAt(parts: string[], index: number): string {
    return index < parts.length ? parts[index] : '';
  }

  /** 任意异常 → 错误串（eval/call 的兜底出口） */
  private static toErrorText(e: ESObject): string {
    if (e instanceof JsEngineError) {
      const engineError: JsEngineError = e;
      return `${JS_ERROR_PREFIX}${engineError.code}: ${engineError.message}`;
    }
    return `${JS_ERROR_PREFIX}UNKNOWN: ${JsEngine.describe(e)}`;
  }

  /** 异常 → 可读串；兼容 BusinessError / Error / 纯字符串 */
  private static describe(e: ESObject): string {
    if (e === undefined) {
      return 'undefined';
    }
    if (e === null) {
      return 'null';
    }
    if (typeof e === 'string') {
      return e as string;
    }
    const err: BusinessError = e as BusinessError;
    if (typeof err.message === 'string' && err.message.length > 0) {
      const code: string = typeof err.code === 'number' ? `code=${err.code} ` : '';
      return code + err.message;
    }
    return `${e as string}`;
  }
}
