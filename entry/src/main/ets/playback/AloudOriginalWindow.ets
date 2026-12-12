/**
 * A3 跟读悬浮窗管理器：复用 AloudFloatWindow 验证过的子窗口三坑模式
 * （不设透明背景、隐藏用 moveWindowTo 而非 destroy、先 show 再 resize）。
 * 只显示当前朗读句，不抢焦点、不消费触摸。
 */
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'AloudOriginalWindow';
const DOMAIN: number = 0x5A3D;
const WIN_NAME: string = 'AloudOriginalWindow';
const OFFSCREEN_X: number = -10000;
const OFFSCREEN_Y: number = -10000;

export class AloudOriginalWindow {
  private static win: window.Window | null = null;
  private static visible: boolean = false;
  private static creating: boolean = false;

  static async show(): Promise<void> {
    if (AloudOriginalWindow.visible || AloudOriginalWindow.creating) {
      return;
    }
    const stage: window.WindowStage | undefined =
      AppStorage.get<window.WindowStage>('mainWindowStage');
    if (stage === undefined) {
      return;
    }
    AloudOriginalWindow.creating = true;
    let fresh: window.Window | null = null;
    try {
      if (AloudOriginalWindow.win === null) {
        fresh = await stage.createSubWindow(WIN_NAME);
        await fresh.setUIContent('pages/AloudOriginalPage');
        await fresh.setWindowFocusable(false);
        await fresh.showWindow();
        const props: window.WindowProperties = await fresh.getWindowProperties();
        const w: number = props.windowRect.width;
        const h: number = props.windowRect.height;
        // 顶部居中但下移到状态栏下方（y=72 被状态栏遮挡），加高到 200vp 显示更多文字
        await fresh.resize(w > 0 ? Math.round(w * 0.9) : 320, 200);
        await fresh.moveWindowTo(Math.round(w * 0.05), 120);
        AloudOriginalWindow.win = fresh;
        fresh = null;
      } else {
        await AloudOriginalWindow.win.showWindow();
      }
      AloudOriginalWindow.visible = true;
    } catch (raw) {
      hilog.warn(DOMAIN, TAG, 'show failed: %{public}s', `${raw}`);
      AloudOriginalWindow.win = null;
      if (fresh !== null) {
        try {
          await fresh.destroyWindow();
        } catch (e) {
        }
      }
    } finally {
      AloudOriginalWindow.creating = false;
    }
  }

  /** 隐藏只移出屏幕，不 destroy —— destroy 失败会造成触摸黑洞且同名无法再创建 */
  static async hide(): Promise<void> {
    const win: window.Window | null = AloudOriginalWindow.win;
    AloudOriginalWindow.visible = false;
    if (win === null) {
      return;
    }
    try {
      await win.moveWindowTo(OFFSCREEN_X, OFFSCREEN_Y);
    } catch (raw) {
      hilog.warn(DOMAIN, TAG, 'hide failed: %{public}s', `${raw}`);
    }
  }
}
