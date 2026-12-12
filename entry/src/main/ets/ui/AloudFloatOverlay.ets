/**
 * 朗读胶囊的**全局浮层**：让胶囊在整个应用的所有页面上都可见。
 *
 * ## 为什么不是子窗口
 *
 * 之前用 `windowStage.createSubWindow` + `moveWindowTo` 做跨页面浮层，
 * 真机上彻底失败：先是 `1300002`（窗口创建不出来），改成能显示之后拖动
 * 完全不跟手 —— 每次移动都是跨进程调用，物理上做不到跟手。
 *
 * `OverlayManager` 是 ArkUI 提供的**应用级浮层**：节点挂在主窗口的 UI 树顶层，
 * 所有页面之上都看得到，但它仍是一个普通 ArkUI 组件 —— 拖动就是渲染层变换，
 * 跟手没有额外成本。
 *
 * ## 显示条件
 *
 * 朗读会话存在 → 显示；会话没了 → 移除。用一个 2 秒轮询来同步这件事，
 * 原因是会话的生命周期不经过页面（后台播放时页面可能早就销毁），
 * 页面钩子靠不住。
 */

// [跟读已停用] 暂时不做跟读悬浮窗，恢复时取消本行注释
// import { AloudOriginalWindow } from '../playback/AloudOriginalWindow';
import { ComponentContent, UIContext } from '@kit.ArkUI';
import { AloudSessionHolder } from '../playback/AloudSessionHolder';
import { AudioSessionHolder } from '../playback/AudioSession';
import { aloudFloatOverlayBuilder } from './AloudFloatBar';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x1A2B;
const TAG: string = 'AloudFloatOverlay';
/** 浮层层级：压在页面内容之上，但不至于盖住系统弹窗 */
const OVERLAY_INDEX: number = 100000;
const SYNC_INTERVAL_MS: number = 2000;

export class AloudFloatOverlay {
  private static uiCtx: UIContext | null = null;
  private static content: ComponentContent<ESObject> | null = null;
  private static timer: number = -1;
  /** 播放页可见时抑制：那一页自己有完整控制（进度/语速/章节），不该再叠一个胶囊 */
  private static suppressed: boolean = false;

  /**
   * 由 EntryAbility 在窗口创建后调用一次。
   *
   * 必须拿**主窗口**的 UIContext：浮层挂在这份上下文上，才能跨页面存在。
   */
  static attach(uiCtx: UIContext): void {
    AloudFloatOverlay.uiCtx = uiCtx;
    AloudFloatOverlay.startAutoSync();
    hilog.info(DOMAIN, TAG, 'attach ok: UIContext 已注入，开始 2s 轮询');
  }

  /** 开始按会话状态自动显示/移除 */
  private static startAutoSync(): void {
    if (AloudFloatOverlay.timer >= 0) {
      return;
    }
    AloudFloatOverlay.timer = setInterval((): void => {
      AloudFloatOverlay.sync();
    }, SYNC_INTERVAL_MS);
  }

  /** 会话在就挂上，会话没了就摘掉（两个方向都幂等） */
  private static sync(): void {
    const hasSession: boolean = AloudSessionHolder.get() !== null;
    // 与音频播放互斥：音频在播时朗读胶囊让位，避免两条浮动条共存
    const audioActive: boolean = AudioSessionHolder.get() !== null;
    const alive: boolean = hasSession && !AloudFloatOverlay.suppressed && !audioActive;
    // 只在状态发生切换时打日志，避免每 2 秒刷屏
    const shown: boolean = AloudFloatOverlay.content !== null;
    if (alive && !shown) {
      hilog.info(DOMAIN, TAG, 'sync: 会话在，挂上胶囊');
      AloudFloatOverlay.show();
    } else if (!alive && shown) {
      hilog.info(DOMAIN, TAG, 'sync: 会话没了或被抑制，移除胶囊');
      AloudFloatOverlay.hide();
    }
  }

  static show(): void {
    if (AloudFloatOverlay.content !== null) {
      return;
    }
    const uiCtx: UIContext | null = AloudFloatOverlay.uiCtx;
    if (uiCtx === null) {
      hilog.warn(DOMAIN, TAG, 'show skipped: UIContext 未注入');
      return;
    }
    try {
      const node: ComponentContent<ESObject> =
        new ComponentContent(uiCtx, wrapBuilder(aloudFloatOverlayBuilder));
      uiCtx.getOverlayManager().addComponentContent(node, OVERLAY_INDEX);
      AloudFloatOverlay.content = node;
      // A3: 跟读原文窗随播控胶囊一起出现（失败静默）
      // [跟读已停用] 恢复时取消注释
      // AloudOriginalWindow.show().catch((): void => {});
      hilog.info(DOMAIN, TAG, 'float bar added');
    } catch (raw) {
      // 失败必须留痕：这是用户唯一的后台播控入口，静默失败等于功能消失
      hilog.error(DOMAIN, TAG, 'show failed: %{public}s', JSON.stringify(raw));
    }
  }

  static hide(): void {
    const node: ComponentContent<ESObject> | null = AloudFloatOverlay.content;
    const uiCtx: UIContext | null = AloudFloatOverlay.uiCtx;
    if (node === null || uiCtx === null) {
      return;
    }
    AloudFloatOverlay.content = null;
    // [跟读已停用] 恢复时取消注释
    // AloudOriginalWindow.hide().catch((): void => {});
    try {
      uiCtx.getOverlayManager().removeComponentContent(node);
      node.dispose();
      hilog.info(DOMAIN, TAG, 'float bar removed');
    } catch (raw) {
      hilog.error(DOMAIN, TAG, 'hide failed: %{public}s', JSON.stringify(raw));
    }
  }

  /**
   * 播放页进出时调用：进去抑制并立即移除，出来解除抑制（轮询会重新挂上）。
   */
  static setSuppressed(value: boolean): void {
    AloudFloatOverlay.suppressed = value;
    AloudFloatOverlay.sync();
  }

  /** 供页面在「进播放页」时主动收起（播放页自己有完整控制，不叠两层） */
  static isShown(): boolean {
    return AloudFloatOverlay.content !== null;
  }
}
