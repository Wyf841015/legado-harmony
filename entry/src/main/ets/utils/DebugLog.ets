/**
 * 阅读模块的诊断日志开关。
 *
 * 那些 `[TURN]` / `[PAGE]` / `[CURL]` / `[ALOUD]` / `[BOOKMARK]` / `[READTIME]` /
 * `[AUTOSAVE]` 前缀的日志，是逐项排障翻页/朗读/书签时留下的，排完没收录。
 *
 * 为什么不能留着：翻页是阅读页最高频的操作，每次 1~2 条 `console.info` 在真机上
 * 都要写 hilog —— 纯诊断开销花在最热路径上。所以要排查时把 DEBUG_READER 改 true。
 *
 * 错误日志（console.error / console.warn）不走这里，永远输出。
 */
export const DEBUG_READER: boolean = false;

/** 诊断日志：默认静默 */
export function rlog(msg: string): void {
  if (DEBUG_READER) {
    console.info(msg);
  }
}
