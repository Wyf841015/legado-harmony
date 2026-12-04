/**
 * 朗读浮动条的应用内子窗口管理。
 *
 * ## 为什么用子窗口
 *
 * 浮动条要在**任何页面**上方都能控制朗读：阅读页、书架、设置、扫描页……
 * 页面内浮层做不到这一点 —— 它只属于自己那一个页面，翻到别处就没了。
 * 子窗口（`windowStage.createSubWindow`）属于窗口栈，浮在主窗口之上，
 * 与当前显示哪个页面无关。
 *
 * 这是**应用内**子窗口，不需要 SYSTEM_ALERT_WINDOW 之类的悬浮窗权限。
 *
 * ## 焦点
 *
 * `setWindowFocusable(false)` 是必须的：否则浮动条会抢输入焦点，
 * 用户在阅读页翻页/输入时焦点被拽走，体验直接崩。
 *
 * ## 状态同步
 *
 * 主窗口写 AppStorage（`aloudFloatPlaying` / `aloudFloatCover` / `aloudFloatBook`），
 * 浮动条页面用 `@StorageLink` 读 —— 单向数据流，不需要窗口间通信。
 */

import { window } from '@kit.ArkUI';
import { display } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

const DOMAIN: number = 0x1A2B;
const TAG: string = 'AloudFloatWindow';

/** 子窗口名（同进程唯一） */
const FLOAT_WIN_NAME: string = 'aloud_float_win';
/** 胶囊本体尺寸（vp） */
const CAPSULE_WIDTH_VP: number = 168;
const CAPSULE_HEIGHT_VP: number = 56;
/**
 * 阴影留白（vp）。窗口必须比胶囊大一圈，否则胶囊的 shadow 会被窗口边界
 * 直接裁掉 —— 看起来就是「贴纸边缘被切平」，不像阅读页底栏那样浮起来。
 */
const SHADOW_PAD_VP: number = 10;
/** 子窗口尺寸 = 胶囊 + 两侧阴影留白 */
const FLOAT_WIDTH_VP: number = CAPSULE_WIDTH_VP + SHADOW_PAD_VP * 2;
const FLOAT_HEIGHT_VP: number = CAPSULE_HEIGHT_VP + SHADOW_PAD_VP * 2;
/** 距屏幕右侧 / 底部的边距（vp） */
const FLOAT_MARGIN_VP: number = 16;

export class AloudFloatWindow {
  /** preferences 库名与位置 key */
  private static readonly PREF_NAME: string = 'aloud_float_window';
  private static readonly KEY_X: string = 'pos_x';
  private static readonly KEY_Y: string = 'pos_y';

  private static win: window.Window | null = null;
  private static visible: boolean = false;
  /** 正在创建中，避免连点导致重复 createSubWindow */
  private static creating: boolean = false;
  /** 胶囊当前左上角位置（px）与尺寸 —— 拖动时以它为基准算绝对位置 */
  private static posX: number = 0;
  private static posY: number = 0;
  private static sizeW: number = 0;
  private static sizeH: number = 0;
  /** 屏幕像素密度（vp → px） */
  private static density: number = 3.5;
  /** 上次停靠位置（px）；-1 表示还没记录过 */
  private static savedX: number = -1;
  private static savedY: number = -1;

  /** 浮动条当前是否显示 */
  static isVisible(): boolean {
    return AloudFloatWindow.visible;
  }

  /**
   * 显示浮动条。
   *
   * 幂等：已经显示时直接返回。没有 windowStage（理论上不会）或创建失败时静默降级 ——
   * 浮动条是增强功能，不能因为它失败把朗读本身带崩。
   */
  static async show(): Promise<void> {
    if (AloudFloatWindow.visible || AloudFloatWindow.creating) {
      return;
    }
    const stage: window.WindowStage | undefined =
      AppStorage.get<window.WindowStage>('mainWindowStage');
    if (stage === undefined) {
      hilog.warn(DOMAIN, TAG, 'no windowStage, skip float bar');
      return;
    }
    AloudFloatWindow.creating = true;
    try {
      if (AloudFloatWindow.win === null) {
        const sub: window.Window = await stage.createSubWindow(FLOAT_WIN_NAME);
        AloudFloatWindow.win = sub;
        // ⚠ 必须把窗口背景设成全透明。
        // 子窗口默认带白色背景，于是胶囊圆角之外全是白的 —— 用户看到的就是
        // 「一个白色长方形上面加个椭圆」。阅读页底栏那种悬浮观感，前提是
        // 窗口本身透明，只有胶囊自己画底色。
        await sub.setWindowBackgroundColor('#00000000');
        await sub.setUIContent('pages/AloudFloatPage');
        // 不抢焦点：否则阅读页翻页/输入时焦点被拽走
        await sub.setWindowFocusable(false);
        await AloudFloatWindow.layout(sub);
      }
      await AloudFloatWindow.requireWin().showWindow();
      AloudFloatWindow.visible = true;
    } catch (raw) {
      hilog.warn(DOMAIN, TAG, 'show failed: %{public}s', JSON.stringify(raw));
    } finally {
      AloudFloatWindow.creating = false;
    }
  }

  /**
   * 隐藏浮动条。
   *
   * API 26 的 `window.Window` 上**没有** `hide()`（编译报
   * `Property 'hide' does not exist on type 'Window'`），所以隐藏 = 销毁子窗口，
   * 下次 show 时重建。重建代价约一百毫秒，但行为确定，比找替代 API 稳。
   */
  static async hide(): Promise<void> {
    if (!AloudFloatWindow.visible) {
      return;
    }
    await AloudFloatWindow.destroy();
  }

  /** 彻底销毁（退出朗读时调一次，释放窗口资源） */
  static async destroy(): Promise<void> {
    const win: window.Window | null = AloudFloatWindow.win;
    AloudFloatWindow.win = null;
    AloudFloatWindow.visible = false;
    if (win === null) {
      return;
    }
    try {
      await win.destroyWindow();
    } catch (raw) {
      hilog.warn(DOMAIN, TAG, 'destroy failed: %{public}s', JSON.stringify(raw));
    }
  }

  /**
   * 读上次停靠位置。应用启动时调一次即可（存进静态字段，show() 直接用）。
   *
   * 用 preferences 而不是自己写文件：这是纯 UI 状态，只有一个 key 对，
   * 不需要事务也不需要跨线程。
   */
  static async loadSavedPosition(ctx: common.Context): Promise<void> {
    try {
      const store: preferences.Preferences = await preferences.getPreferences(ctx, AloudFloatWindow.PREF_NAME);
      const x: number = await store.get(AloudFloatWindow.KEY_X, -1) as number;
      const y: number = await store.get(AloudFloatWindow.KEY_Y, -1) as number;
      AloudFloatWindow.savedX = x;
      AloudFloatWindow.savedY = y;
    } catch (raw) {
      hilog.warn(DOMAIN, TAG, 'loadSavedPosition failed: %{public}s', JSON.stringify(raw));
    }
  }

  /** 记住当前位置（拖动结束时调，不要在手势过程中调 —— 会疯狂写盘） */
  static async savePosition(ctx: common.Context): Promise<void> {
    try {
      const store: preferences.Preferences = await preferences.getPreferences(ctx, AloudFloatWindow.PREF_NAME);
      await store.put(AloudFloatWindow.KEY_X, AloudFloatWindow.posX);
      await store.put(AloudFloatWindow.KEY_Y, AloudFloatWindow.posY);
      await store.flush();
      AloudFloatWindow.savedX = AloudFloatWindow.posX;
      AloudFloatWindow.savedY = AloudFloatWindow.posY;
    } catch (raw) {
      hilog.warn(DOMAIN, TAG, 'savePosition failed: %{public}s', JSON.stringify(raw));
    }
  }

  /** 胶囊左上角当前 x（px）——拖动起点用 */
  static currentX(): number {
    return AloudFloatWindow.posX;
  }

  /** 胶囊左上角当前 y（px）——拖动起点用 */
  static currentY(): number {
    return AloudFloatWindow.posY;
  }

  /** vp → px */
  static vpToPx(vp: number): number {
    return vp * AloudFloatWindow.density;
  }

  /**
   * 把胶囊移到绝对位置（px），并夹在屏幕内。
   *
   * 夹边很有必要：用户拖到屏幕外就再也抓不回来了（子窗口不能靠系统手势找回）。
   */
  static moveTo(x: number, y: number): void {
    const win: window.Window | null = AloudFloatWindow.win;
    if (win === null) {
      return;
    }
    const screen = display.getDefaultDisplaySync();
    const maxX: number = screen.width - AloudFloatWindow.sizeW;
    const maxY: number = screen.height - AloudFloatWindow.sizeH;
    const nx: number = Math.max(0, Math.min(Math.round(x), Math.max(0, maxX)));
    const ny: number = Math.max(0, Math.min(Math.round(y), Math.max(0, maxY)));
    AloudFloatWindow.posX = nx;
    AloudFloatWindow.posY = ny;
    win.moveWindowTo(nx, ny).catch((raw: ESObject): void => {
      hilog.warn(DOMAIN, TAG, 'move failed: %{public}s', JSON.stringify(raw));
    });
  }

  /** 摆放位置：右下角，避开底部导航条 */
  private static async layout(win: window.Window): Promise<void> {
    const density: number = display.getDefaultDisplaySync().densityPixels;
    const screenW: number = display.getDefaultDisplaySync().width;
    const screenH: number = display.getDefaultDisplaySync().height;
    const w: number = Math.round(FLOAT_WIDTH_VP * density);
    const h: number = Math.round(FLOAT_HEIGHT_VP * density);
    const margin: number = Math.round(FLOAT_MARGIN_VP * density);
    // 底部多留一档：避开系统手势条
    const bottomGap: number = margin + Math.round(24 * density);
    AloudFloatWindow.density = density;
    AloudFloatWindow.sizeW = w;
    AloudFloatWindow.sizeH = h;
    // 有记住的位置就用它（用户上次拖到哪就在哪），否则贴右下角
    const rememberedX: number = AloudFloatWindow.savedX;
    const rememberedY: number = AloudFloatWindow.savedY;
    if (rememberedX >= 0 && rememberedY >= 0) {
      AloudFloatWindow.posX = Math.max(0, Math.min(Math.round(rememberedX), Math.max(0, screenW - w)));
      AloudFloatWindow.posY = Math.max(0, Math.min(Math.round(rememberedY), Math.max(0, screenH - h)));
    } else {
      AloudFloatWindow.posX = screenW - w - margin;
      AloudFloatWindow.posY = screenH - h - bottomGap;
    }
    await win.resize(w, h);
    await win.moveWindowTo(AloudFloatWindow.posX, AloudFloatWindow.posY);
  }

  private static requireWin(): window.Window {
    const win: window.Window | null = AloudFloatWindow.win;
    if (win === null) {
      throw new Error('float window not created');
    }
    return win;
  }
}
