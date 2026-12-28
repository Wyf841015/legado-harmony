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
import { BgmPlayer } from './BgmPlayer';

export class AloudSessionHolder {
  private static current: ReadAloudSession | null = null;
  /** 当前会话对应的书（用于判断「重进播放页能不能复用」） */
  private static currentBookUrl: string = '';

  /**
   * 取当前会话（没有、或已释放则 null）。
   *
   * 已释放的一律当空处理 —— 这是最后一道安全网。历史上出过「holder 里残留
   * 一个已 release 的会话，重进播放页接管它，一按播放就报
   * 『播放器已释放，无法继续播放』」。与其在每个调用点判断，不如在这里堵死。
   */
  static get(): ReadAloudSession | null {
    const session: ReadAloudSession | null = AloudSessionHolder.current;
    if (session === null) {
      return null;
    }
    if (session.isReleased()) {
      AloudSessionHolder.current = null;
      AloudSessionHolder.currentBookUrl = '';
      return null;
    }
    return session;
  }

  /** 当前会话是不是这本书的（已释放的不算） */
  static owns(bookUrl: string): boolean {
    const session: ReadAloudSession | null = AloudSessionHolder.get();
    return session !== null && bookUrl.length > 0 && AloudSessionHolder.currentBookUrl === bookUrl;
  }

  /** 接管一个会话（页面创建后立刻调用） */
  static set(session: ReadAloudSession | null, bookUrl: string): void {
    AloudSessionHolder.current = session;
    AloudSessionHolder.currentBookUrl = session === null ? '' : bookUrl;
  }

  /** 是否正在持有一个还能用的会话 */
  static has(): boolean {
    return AloudSessionHolder.get() !== null;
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
    BgmPlayer.shared().stop();
    if (session !== null) {
      await session.release();
    }
    // 长时任务一并收掉：不收会一直挂一条「正在后台播放」通知。
    // 这里而不是页面里做，是因为「停止」可能是浮动条触发的，那时页面早没了。
    //
    // 但要看一眼期间有没有新会话顶上来：换书时旧会话的 release 是异步飞的，
    // 新会话此刻可能已经开始播、长时任务也已经重新申请了 —— 这时再收，
    // 等于把新会话的长时任务掐掉，切到后台就被冻结。
    if (AloudSessionHolder.current === null) {
      await MediaSessionBridge.releaseKeepAlive(MediaSessionBridge.TAG_ALOUD);
      // 实况窗也要撤：原来只收长时任务，AVSession 留着，系统锁屏/顶部
      // 一直显示「朗读中」—— 被音频互斥踢掉时尤其明显（旧播控赖着不走）。
      // 期间若有新会话顶上来（current 非空）就不撤，交给新会话接管。
      try {
        await MediaSessionBridge.shared().destroy(MediaSessionBridge.TAG_ALOUD);
      } catch (e) {
        // 撤销失败不影响朗读已停
      }
    }
  }
}
