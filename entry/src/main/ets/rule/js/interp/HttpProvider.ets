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

  /**
   * 同步取**原始字节**（字体 / 图片等二进制内容）。
   *
   * 文本接口 syncGet 走的是 UTF-8 字符串通道，TTF 里 0x80 以上的字节会被替换成
   * U+FFFD —— 字体解析必然失败。所以二进制必须单独一条：实现方用 native 的
   * syncRequestBase64 拿 base64 再解回字节。
   *
   * @returns 成功返回字节；失败 / 环境不支持返回 null（调用方按"取不到"处理）
   */
  syncGetBytes(url: string, headers: string[], timeoutMs: number): Uint8Array | null;

  /** 当前环境有没有可用的 HTTP 能力（没注入时上层可据此提示用户） */
  available(): boolean;
}
