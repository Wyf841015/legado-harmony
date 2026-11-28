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
import { evalJsSync } from './interp/JsInterp';

/**
 * 同步 @js 求值器。
 *
 * 一次求值 = 新建解释器（脚本之间不共享变量，避免一个源污染另一个源）。
 * 解释器内部有步数/递归上限，书源里的死循环不会卡死调用线程。
 */
export class SyncJsEvaluator implements JsEvaluator, JsBridgeLike {
  /** 是否在出错时抛出（默认 false：返回空串并记录，规则层自行降级） */
  private throwOnError: boolean = false;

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
  evalJs(script: string, bindings: Map<string, string>): string {
    const prepared: Map<string, string> = this.withDefaults(bindings);
    try {
      return evalJsSync(script, prepared);
    } catch (raw) {
      const err = raw as Error;
      if (this.throwOnError) {
        throw new Error(`@js 求值失败：${err.message}`);
      }
      console.warn(`[@js] 求值失败（返回空串）：${err.message} ｜ 脚本：${clip(script)}`);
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
