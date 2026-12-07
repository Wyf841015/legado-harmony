/**
 * 断点观察器 —— 把「当前窗口宽度」发布到 AppStorage，页面用 @StorageProp 就能响应式。
 *
 * 为什么需要它：
 *   工程里 hmosColumnsOf() / hmosMarginOf() 这些断点工具早就写好了，但**没有页面用**。
 *   原因是页面拿不到「当前窗口宽度」这个值 —— 各页要么写死手机布局，要么像
 *   BookshelfPage / ReaderPage 那样自己在根容器上挂 onAreaChange（只有 2 个页面做了）。
 *
 *   这里统一在 UI 上下文（MainTabsPage）注册一次窗口尺寸监听，
 *   之后任何页面只要：
 *
 *     @StorageProp(BP_WIDTH) winWidth: number = 360;
 *
 *   就能在窗口变化（分屏、折叠屏展开、平板横竖屏切换）时自动拿到新宽度并重绘。
 *
 * 为什么不在 EntryAbility 里注册：
 *   windowSizeChange 回调给的是 px，转 vp 要用全局 px2vp()，
 *   该函数依赖 UI 上下文，在 UIAbility 里调用会拿不到正确的 display 密度。
 */

import { window } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  HMOS_BREAKPOINT_XS, HMOS_BREAKPOINT_SM, HMOS_BREAKPOINT_MD, HMOS_BREAKPOINT_XL
} from './HmosTokens';
import { display } from '@kit.ArkUI';

const DOMAIN: number = 0x0000;
const TAG: string = 'BreakpointObserver';

/** AppStorage 键：当前窗口宽度（vp） */
export const BP_WIDTH: string = 'hmosWindowWidthVp';

/**
 * AppStorage 键：折叠屏形态（1=折叠 / 2=展开 / 3=悬停半折 / 0=非折叠设备）。
 * 悬停态（半折）是平板/折叠屏里唯一**需要额外布局**的形态：
 * 窗口只剩上半屏，内容必须上移、操作区下沉到下半屏，否则点不到。
 */
export const BP_FOLD: string = 'hmosFoldStatus';

/** 折叠态取值（对齐 display.FoldStatus：1 FOLDED / 2 EXPANDED / 3 HALF_FOLDED） */
export class BpFold {
  static readonly NONE: number = 0;
  static readonly FOLDED: number = 1;
  static readonly EXPANDED: number = 2;
  static readonly HALF_FOLDED: number = 3;
}

/** 是否悬停半折（布局需要「上内容 / 下操作」的专用排布） */
export function isHalfFolded(foldStatus: number): boolean {
  return foldStatus === BpFold.HALF_FOLDED;
}

/**
 * 内容区最大宽度（vp）—— 大屏上正文/设置项不该被拉到满宽。
 *
 * 用法（页面加两行即可）：
 *   @StorageProp(BP_WIDTH) winWidth: number = 360;
 *   …
 *   .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
 *
 * 手机返回 Number.MAX_SAFE_INTEGER（等于不限制），避免给窄屏加无谓的约束。
 */
export function contentMaxWidthOf(windowWidthVp: number): number {
  if (windowWidthVp >= HMOS_BREAKPOINT_XL) {
    return 960;   // 超大屏（平板横屏顶格）：一行 ~34 字，仍在舒适区
  }
  if (windowWidthVp >= HMOS_BREAKPOINT_MD) {
    return 840;   // 平板横屏：原来 760 偏窄，左右大片留白
  }
  if (windowWidthVp >= HMOS_BREAKPOINT_SM) {
    return 720;   // 折叠展开 / 平板竖屏：原来 640 偏窄
  }
  return Number.MAX_SAFE_INTEGER;
}

export class BreakpointObserver {
  private static installed: boolean = false;
  private static registeredWin: window.Window | null = null;
  /** 保存回调引用，便于未来解绑（窗口销毁时） */
  private static sizeHandler: ((size: window.Size) => void) | null = null;
  /** 折叠态回调引用（解绑用） */
  private static foldHandler: ((status: display.FoldStatus) => void) | null = null;

  /**
   * 注册窗口尺寸监听并把当前宽度写入 AppStorage。
   * 幂等：重复调用只生效一次。必须在 UI 上下文（页面 aboutToAppear）调用。
   */
  static install(): void {
    if (BreakpointObserver.installed) {
      return;
    }
    BreakpointObserver.installed = true;
    BreakpointObserver.publish(360); // 兜底初值，避免页面首帧读到 undefined

    window.getLastWindow(getContext()).then((win: window.Window): void => {
      BreakpointObserver.registeredWin = win;
      const props: window.WindowProperties = win.getWindowProperties();
      BreakpointObserver.publishFromPx(props.windowRect.width);

      BreakpointObserver.sizeHandler = (size: window.Size): void => {
        BreakpointObserver.publishFromPx(size.width);
      };
      try {
        win.on('windowSizeChange', BreakpointObserver.sizeHandler);
      } catch (e) {
        const err = e as BusinessError;
        hilog.warn(DOMAIN, TAG, 'on(windowSizeChange) failed: %{public}s', err.message);
      }
    }).catch((e: BusinessError): void => {
      hilog.warn(DOMAIN, TAG, 'getLastWindow failed: %{public}s', e.message);
    });

    BreakpointObserver.installFoldListener();
  }

  /**
   * 折叠屏形态监听。
   *
   * 只做一件事：把 FoldStatus 发布到 `BP_FOLD`，页面据此决定是否走悬停态布局。
   * 非折叠设备不会回调，`BP_FOLD` 保持 0（`BpFold.NONE`）。
   * 全程 try/catch：老机型 / 模拟器上没有该事件也不能影响主流程。
   */
  private static installFoldListener(): void {
    try {
      const st: display.FoldStatus = display.getFoldStatus();
      BreakpointObserver.publishFold(st);
    } catch (e) {
      const err = e as BusinessError;
      hilog.info(DOMAIN, TAG, 'getFoldStatus 不可用（非折叠设备）：%{public}s', err.message);
    }
    BreakpointObserver.foldHandler = (status: display.FoldStatus): void => {
      BreakpointObserver.publishFold(status);
    };
    try {
      display.on('foldStatusChange', BreakpointObserver.foldHandler);
    } catch (e) {
      const err = e as BusinessError;
      hilog.info(DOMAIN, TAG, 'on(foldStatusChange) 不可用：%{public}s', err.message);
    }
  }

  /** 发布折叠态（值没变不写） */
  private static publishFold(status: display.FoldStatus): void {
    const v: number = status as number;
    if (AppStorage.get<number>(BP_FOLD) !== v) {
      AppStorage.setOrCreate<number>(BP_FOLD, v);
      hilog.info(DOMAIN, TAG, '折叠态变化：%{public}d', v);
    }
  }

  /** 窗口宽度（px）→ vp 后发布 */
  private static publishFromPx(widthPx: number): void {
    if (widthPx <= 0) {
      return;
    }
    let widthVp: number = widthPx;
    try {
      widthVp = px2vp(widthPx);
    } catch (e) {
      // 极少数场景下 display 未就绪，退回按 px 记（页面只用它做断点比较，偏差可容忍）
      widthVp = widthPx;
    }
    BreakpointObserver.publish(widthVp);
  }

  /** 发布到 AppStorage（值没变不写，避免无谓重绘） */
  private static publish(widthVp: number): void {
    const w: number = Math.round(widthVp);
    if (w <= 0) {
      return;
    }
    if (AppStorage.get<number>(BP_WIDTH) !== w) {
      AppStorage.setOrCreate<number>(BP_WIDTH, w);
    }
    // 断点档位不再单独发布：全工程只用 contentMaxWidthOf(宽度) 这一个入口，
    // 多一套 BP_LEVEL 只会让后来人以为断点是三档（曾经就是三档）。

  }

  /** 解绑（一般不需要；窗口销毁/热重载时用） */
  static uninstall(): void {
    const win = BreakpointObserver.registeredWin;
    const handler = BreakpointObserver.sizeHandler;
    if (win !== null && handler !== null) {
      try {
        win.off('windowSizeChange', handler);
      } catch (e) {
        const err = e as BusinessError;
        hilog.warn(DOMAIN, TAG, 'off(windowSizeChange) failed: %{public}s', err.message);
      }
    }
    const fold = BreakpointObserver.foldHandler;
    if (fold !== null) {
      try {
        display.off('foldStatusChange', fold);
      } catch (e) {
        const err = e as BusinessError;
        hilog.warn(DOMAIN, TAG, 'off(foldStatusChange) failed: %{public}s', err.message);
      }
    }
    BreakpointObserver.registeredWin = null;
    BreakpointObserver.sizeHandler = null;
    BreakpointObserver.foldHandler = null;
    BreakpointObserver.installed = false;
  }
}
