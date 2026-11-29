/**
 * 同步 HTTP 的能力接口。
 *
 * 为什么要有这一层：真正发请求的实现（utils/SyncHttp）依赖原生库 libentry.so，
 * 而解释器（rule/js/interp）是纯逻辑、必须在 Node 里能跑单测。直接 import 会让
 * 「解释器单测」连带加载原生模块而崩掉（Cannot find module 'libentry.so'）。
 *
 * 所以解释器只认这个接口，由上层（JsEvaluatorAdapter / AnalyzeRule）在 App 运行时
 * 注入真实实现；单测环境不注入，java.ajax 会返回空串并记 warning —— 明确降级，
 * 不静默给错值。
 */
export interface HttpProvider {
  /**
   * 同步 GET。
   *
   * @returns 成功返回响应体；失败返回空串（失败原因由实现方自行记日志）
   */
  syncGet(url: string, headers: string[], timeoutMs: number): string;

  /** 同步 POST；失败返回空串 */
  syncPost(url: string, body: string, headers: string[], timeoutMs: number): string;

  /** 当前环境有没有可用的 HTTP 能力（没注入时上层可据此提示用户） */
  available(): boolean;
}
