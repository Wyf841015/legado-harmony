/**
 * @js 求值器适配层：把同步解释器接到规则引擎的注入点上。
 *
 * 规则引擎当初就留了接口（文件注释里写着"必须注入，本文件不 import JsEngine"）：
 *   AnalyzeUrl.JsEvaluator.evalJs(script, bindings): string
 *   AnalyzeRule.JsBridgeLike.evalJs(script, bindings): string
 * 但**从来没有人实现过** —— 所以 every `@js:` 规则都被跳过，只打一条 warning。
 *
 * 本文件就是那个实现，两处接口共用同一个解释器实例（无状态，可复用）。
 *
 * 绑定变量（与 legado AnalyzeRule.evalJS 对齐）：
 *   result  —— 该 JS 段之前的文本（@js 最常见用法就是处理它）
 *   baseUrl / title / key / page / src / bookSourceUrl …
 * 由调用方通过 bindings 传入；这里额外保证 `result` 一定存在（缺省空串），
 * 免得书源写 `result.replace(...)` 时报"不能读取 undefined 的 replace"。
 */
import { JsEvaluator } from '../engine/AnalyzeUrl';
import { JsBridgeLike } from '../engine/AnalyzeRule';
import { evalJsSync, evalJsStructuredSync } from './interp/JsInterp';
import { RuleHost } from './interp/RuleHost';
import { HttpProvider } from './interp/HttpProvider';
import { SyncHttp, SyncHttpOptions, SyncHttpResult } from '../../utils/SyncHttp';
import { SettingsBridge, KEY_ENABLE_JS_ENGINE } from '../../utils/SettingsBridge';
import { JsAsyncCache, JsAsyncPendingError } from './interp/JsAsyncOp';

/**
 * 同步 @js 求值器。
 *
 * 一次求值 = 新建解释器（脚本之间不共享变量，避免一个源污染另一个源）。
 * 解释器内部有步数/递归上限，书源里的死循环不会卡死调用线程。
 */
export class SyncJsEvaluator implements JsEvaluator, JsBridgeLike {
  /** 是否在出错时抛出（默认 false：返回空串并记录，规则层自行降级） */
  private throwOnError: boolean = false;

  /**
   * 重放缓存（异步解释器的重放驱动会设置它）。
   * 非 null 时解释器处于"重放模式"：`webView` 族查缓存/抛 pending，`ajax` 也走缓存。
   */
  private replayCache: JsAsyncCache | null = null;

  /**
   * 求值失败日志去重（脚本摘要 → 次数）。
   *
   * 全量搜索时一个病态源会给每个 item 跑同一条失败 @js 规则，
   * 几百次同步 console.warn 落盘 + 异常对象构造会占满主线程（真机 THREAD_BLOCK_6S）。
   * 同一脚本只打第一条 + 每 50 条汇总一次，避免日志风暴；
   * 求值本身照常返回空串，不影响语义。定期清空防无限增长。
   */
  private failedScriptCounts: Map<string, number> = new Map<string, number>();

  /**
   * 记一次求值失败，返回是否该打日志。
   *
   * 全量搜索时一个病态源会给每个 item 跑同一条失败 @js 规则：
   * 每次同步 console.warn 落盘 + 异常对象构造会占满主线程（真机 THREAD_BLOCK_6S）。
   * 同一脚本只打第一条 + 每 50 条汇总一次，求值本身照常返回空串，不影响语义。
   */
  private shouldLogFailure(script: string): boolean {
    const key: string = script.length > 200 ? script.substring(0, 200) : script;
    const n: number = (this.failedScriptCounts.get(key) ?? 0) + 1;
    this.failedScriptCounts.set(key, n);
    if (this.failedScriptCounts.size > 256) {
      this.failedScriptCounts.clear();
    }
    return n === 1 || n % 50 === 0;
  }

  /** 设置重放缓存（AnalyzeRule 的重放驱动调用） */
  setReplayCache(cache: JsAsyncCache | null): void {
    this.replayCache = cache;
  }

  constructor(throwOnError: boolean = false) {
    this.throwOnError = throwOnError;
  }

  /**
   * 同步求值。
   *
   * 出错策略：
   *   · throwOnError=true  → 抛出（书源调试页用，能看到真实错误）
   *   · throwOnError=false → 返回空串（阅读路径用，避免一条坏规则炸掉整章抓取）
   *   两种都不静默当成功：非抛错路径会打 console.warn，日志里能查到。
   */
  evalJs(script: string, bindings: Map<string, string>, host?: RuleHost | null,
    sharedVars?: Map<string, string> | null): string {
    // 「JavaScript 引擎」开关关闭时，@js 段直接返回空串（省内存/避免执行不受信任脚本）
    if (!SettingsBridge.bool(KEY_ENABLE_JS_ENGINE, true)) {
      return '';
    }
    const prepared: Map<string, string> = this.withDefaults(bindings);
    const ruleHost: RuleHost | null = (host === undefined) ? null : host;
    const vars: Map<string, string> | null = (sharedVars === undefined) ? null : sharedVars;
    try {
      return evalJsSync(script, prepared, ruleHost, SHARED_HTTP_PROVIDER, vars, this.replayCache);
    } catch (raw) {
      // "需要异步"信号必须穿透：被降级成空串的话，重放驱动就永远接不到了
      if (raw instanceof JsAsyncPendingError) {
        throw raw;
      }
      const err = raw as Error;
      if (this.throwOnError) {
        throw new Error(`@js 求值失败：${err.message}`);
      }
      if (this.shouldLogFailure(script)) {
        console.warn(`[@js] 求值失败（返回空串）：${err.message} ｜ 脚本：${clip(script)}`);
      }
      return '';
    }
  }

  /**
   * 结构化求值：数组/对象结果以 JSON 文本返回（供规则引擎取元素列表用）。
   *
   * 与 evalJs 的区别只在返回值序列化方式：evalJs 遵循 JS 语义
   * （对象数组 → "[object Object]"），这里对数组/对象走 JSON，能还原结构。
   */
  evalJsStructured(script: string, bindings: Map<string, string>,
    host?: RuleHost | null, sharedVars?: Map<string, string> | null): string {
    if (!SettingsBridge.bool(KEY_ENABLE_JS_ENGINE, true)) {
      return '[]';
    }
    const prepared: Map<string, string> = this.withDefaults(bindings);
    const ruleHost: RuleHost | null = (host === undefined) ? null : host;
    try {
      return evalJsStructuredSync(script, prepared, ruleHost, SHARED_HTTP_PROVIDER,
        (sharedVars === undefined) ? null : sharedVars, this.replayCache);
    } catch (raw) {
      if (raw instanceof JsAsyncPendingError) {
        throw raw;
      }
      const err = raw as Error;
      if (this.throwOnError) {
        throw new Error(`@js 求值失败：${err.message}`);
      }
      if (this.shouldLogFailure(script)) {
        console.warn(`[@js] 结构化求值失败（返回空串）：${err.message} ｜ 脚本：${clip(script)}`);
      }
      return '';
    }
  }

  /** 保证 result 等常用绑定存在 */
  private withDefaults(bindings: Map<string, string>): Map<string, string> {
    const out: Map<string, string> = new Map<string, string>();
    if (bindings !== null && bindings !== undefined) {
      bindings.forEach((v: string, k: string): void => {
        out.set(k, v);
      });
    }
    if (!out.has('result')) {
      out.set('result', '');
    }
    if (!out.has('baseUrl')) {
      out.set('baseUrl', '');
    }
    return out;
  }
}

/** 脚本截断（日志用） */
function clip(script: string): string {
  const s: string = script === null || script === undefined ? '' : script;
  return s.length <= 120 ? s : s.substring(0, 117) + '...';
}

/** 共享实例（阅读/搜索路径用：出错降级为空串） */
export const SHARED_JS_EVALUATOR: SyncJsEvaluator = new SyncJsEvaluator(false);

/** 调试实例（书源调试页用：出错抛出，能看到具体错误） */
export const DEBUG_JS_EVALUATOR: SyncJsEvaluator = new SyncJsEvaluator(true);


/**
 * 把 utils/SyncHttp（原生同步 HTTP）适配成解释器认的 HttpProvider。
 *
 * 放在这里而不是 interp 目录：native 依赖只允许出现在 App 运行时的这一侧，
 * 解释器本身保持纯逻辑，这样 Node 单测能直接跑。
 */
export class SyncHttpProvider implements HttpProvider {
  /**
   * 同步 HTTP 失败日志去重（URL → 次数）。
   * 病态源会对每个 item 请求同一个失败接口（真机 9 次/5s），
   * 同步 console.warn 落盘会占满主线程；同一 URL 只打第一条。
   */
  private failedUrls: Set<string> = new Set<string>();

  available(): boolean {
    // https 需要 TLS 库；实测本机设备无 libcurl/libssl，此时仍可走明文 http
    return true;
  }

  syncGet(url: string, headers: string[], timeoutMs: number): string {
    const opt: SyncHttpOptions = {
      url: url, method: 'GET', headers: headers, timeoutMs: timeoutMs
    };
    const r: SyncHttpResult = SyncHttp.request(opt);
    if (!r.ok) {
      const key: string = url.length > 120 ? url.substring(0, 120) : url;
      if (!this.failedUrls.has(key)) {
        this.failedUrls.add(key);
        if (this.failedUrls.size > 256) {
          this.failedUrls.clear();
        }
        console.warn(`[SyncHttpProvider] ${r.error}`);
      }
      return '';
    }
    return r.text;
  }

  syncGetBytes(url: string, headers: string[], timeoutMs: number): Uint8Array | null {
    const opt: SyncHttpOptions = {
      url: url, method: 'GET', headers: headers, timeoutMs: timeoutMs
    };
    return SyncHttp.requestBytes(opt);
  }

  syncPost(url: string, body: string, headers: string[], timeoutMs: number): string {
    const opt: SyncHttpOptions = {
      url: url, method: 'POST', body: body, headers: headers, timeoutMs: timeoutMs
    };
    const r: SyncHttpResult = SyncHttp.request(opt);
    if (!r.ok) {
      const key: string = 'POST ' + (url.length > 120 ? url.substring(0, 120) : url);
      if (!this.failedUrls.has(key)) {
        this.failedUrls.add(key);
        if (this.failedUrls.size > 256) {
          this.failedUrls.clear();
        }
        console.warn(`[SyncHttpProvider] ${r.error}`);
      }
      return '';
    }
    return r.text;
  }
}

/** 共享实例 */
export const SHARED_HTTP_PROVIDER: SyncHttpProvider = new SyncHttpProvider();
