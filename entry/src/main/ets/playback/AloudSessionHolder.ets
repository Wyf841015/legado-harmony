/**
 * 朗读会话的全局持有者。
 *
 * ## 为什么需要它
 *
 * 会话原来挂在 `ReadAloudPage` 的字段上，页面一销毁（`aboutToDisappear`）
 * 就 `release()` —— 所以退出播放页声音立刻断，`backgroundModes: audioPlayback`
 * 和长时任务全白配了：根本没东西在播。
 *
 * 现在会话活在这里，直到用户主动点「停止」。
 *
 * ## 边界
 *
 * 只保证**应用内**存活：退到后台、切到别的页面、锁屏都继续播（长时任务顶着）。
 * 系统在极端内存压力下回收进程时朗读仍会停 —— 这是正常的，不做跨进程恢复。
 *
 * ## 与页面的关系
 *
 * 页面只是「一个观察者」：进来时 `wireListener()` 绑定回调、把会话状态搬进
 * `@State`；离开时 `listener.detach()` 把回调换成空函数，避免回调打到已销毁
 * 页面的 @State 上。会话本身不动。
 */

import { ReadAloudSession } from './ReadAloudWiring';
import { MediaSessionBridge } from './MediaSessionBridge';

export class AloudSessionHolder {
  private static current: ReadAloudSession | null = null;
  /** 当前会话对应的书（用于判断「重进播放页能不能复用」） */
  private static currentBookUrl: string = '';

  /** 取当前会话（没有则 null） */
  static get(): ReadAloudSession | null {
    return AloudSessionHolder.current;
  }

  /** 当前会话是不是这本书的 */
  static owns(bookUrl: string): boolean {
    return AloudSessionHolder.current !== null
      && bookUrl.length > 0
      && AloudSessionHolder.currentBookUrl === bookUrl;
  }

  /** 接管一个会话（页面创建后立刻调用） */
  static set(session: ReadAloudSession | null, bookUrl: string): void {
    AloudSessionHolder.current = session;
    AloudSessionHolder.currentBookUrl = session === null ? '' : bookUrl;
  }

  /** 是否正在持有会话 */
  static has(): boolean {
    return AloudSessionHolder.current !== null;
  }

  /**
   * 释放会话（用户点「停止」、或换书朗读时）。
   *
   * 这是**唯一**真正停止朗读的地方 —— 页面销毁、返回键都不该调它。
   */
  static async release(): Promise<void> {
    const session: ReadAloudSession | null = AloudSessionHolder.current;
    AloudSessionHolder.current = null;
    AloudSessionHolder.currentBookUrl = '';
    if (session !== null) {
      await session.release();
    }
    // 长时任务一并收掉：不收会一直挂一条「正在后台播放」通知。
    // 这里而不是页面里做，是因为「停止」可能是浮动条触发的，那时页面早没了。
    await MediaSessionBridge.releaseKeepAlive();
  }
}
