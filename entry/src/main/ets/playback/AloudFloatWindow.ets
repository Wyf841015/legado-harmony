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
import { AloudOriginalWindow } from './AloudOriginalWindow';
import { display } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

const DOMAIN: number = 0x1A2B;
const TAG: string = 'AloudFloatWindow';

/** 子窗口名（同进程唯一） */
const FLOAT_WIN_NAME: string = 'aloud_float_win';
/**
 * 「隐藏」时把窗口挪到这里。
 * 远在屏幕之外 —— 既看不见，也不会拦截任何触摸。子窗口即使不可获焦
 * 仍会消费触摸事件，所以必须真的移出去，不能只靠透明。
 */
const OFFSCREEN_X: number = -10000;
const OFFSCREEN_Y: number = -10000;
/** 胶囊本体尺寸（vp） */
const CAPSULE_WIDTH_VP: number = 168;
const CAPSULE_HEIGHT_VP: number = 56;
/**
 * 阴影留白（vp）。窗口必须比胶囊大一圈，否则胶囊的 shadow 会被窗口边界
 * 直接裁掉 —— 看起来就是「贴纸边缘被切平」，不像阅读页底栏那样浮起来。
 */
const SHADOW_PAD_VP: number = 10;
/** 子窗口尺寸 = 胶囊本体（不留阴影留白：阴影在窗口内本来就画不出来，白占地方） */
const FLOAT_WIDTH_VP: number = CAPSULE_WIDTH_VP;
const FLOAT_HEIGHT_VP: number = CAPSULE_HEIGHT_VP;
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
  /** 上次创建是否失败（失败后允许下一次重试，但不做无限重连） */
  private static createFailed: boolean = false;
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
    // 半成品窗口的临时引用：只有全部步骤成功才转正成 win。
    // 失败必须把它销毁掉，否则下次同名 createSubWindow 会一直冲突。
    let fresh: window.Window | null = null;
    try {
      if (AloudFloatWindow.win === null) {
        fresh = await stage.createSubWindow(FLOAT_WIN_NAME);
        // ⚠ 这里**不能**调 setWindowBackgroundColor('#00000000')。
        // 试过一次：加上它之后窗口再也创建不出来，hilog 一路
        // `show failed: {"code":1300002}` —— 用户看到的「胶囊不见」就是从
        // 这一步开始的（在它之前的版本胶囊是能正常显示的）。
        // 白底问题改用**窗口圆角**解决：窗口切成胶囊形状，它自己的底色就成了
        // 胶囊底，圆角之外没有多余的白色矩形。
        // 圆角 API 若不可用（异常）也只是退化成方角，不影响显示。
        try {
          await fresh.setWindowCornerRadius(Math.round(CAPSULE_HEIGHT_VP / 2));
        } catch (e) {
        }
        await fresh.setUIContent('pages/AloudFloatPage');
        // 不抢焦点：否则阅读页翻页/输入时焦点被拽走
        await fresh.setWindowFocusable(false);
        // ⚠⚠ 顺序不能反：**先 showWindow 再 resize / moveWindowTo**。
        // 窗口还没显示时调这些会抛 1300002（窗口未找到），而这条链路上的
        // 异常会让整个 show() 失败 —— 表现就是「胶囊从来没出现过」。
        // 真机日志实证：show failed: {"code":1300002}
        await fresh.showWindow();
        await AloudFloatWindow.layout(fresh);
        AloudFloatWindow.win = fresh;
        fresh = null;
      } else {
        // 复用已有窗口：hide() 只是把它移到屏幕外，这里移回来。
        // 同样先确保它是显示态，再摆位置。
        const win: window.Window = AloudFloatWindow.requireWin();
        await win.showWindow();
        if (AloudFloatWindow.posX <= 0 && AloudFloatWindow.posY <= 0) {
          await AloudFloatWindow.layout(win);
        } else {
          await win.moveWindowTo(AloudFloatWindow.posX, AloudFloatWindow.posY);
        }
      }
      AloudFloatWindow.visible = true;
      // A3: 跟读原文窗随播控胶囊一起出现（失败静默，不影响播控）
      AloudOriginalWindow.show().catch((): void => {});
    } catch (raw) {
      // 失败必须留痕：胶囊是用户唯一的后台播控入口，静默失败等于功能消失
      hilog.error(DOMAIN, TAG, 'show failed: %{public}s', JSON.stringify(raw));
      AloudFloatWindow.createFailed = true;
      AloudFloatWindow.win = null;
      if (fresh !== null) {
        try {
          await fresh.destroyWindow();
        } catch (e) {
          // 销毁也失败就只能留给系统回收了
        }
      }
    } finally {
      AloudFloatWindow.creating = false;
    }
  }

  /**
   * 隐藏浮动条。
   *
   * ⚠ 这里**只把窗口移到屏幕外，绝不销毁**。踩过两个连环坑：
   *
   * 1. 子窗口即使 `setWindowFocusable(false)`，**仍然会消费触摸事件**。
   *    所以销毁失败时它会变成一块看不见的「触摸黑洞」—— 位置正好压在
   *    阅读页右下角，那里的翻页/菜单点不动，用户感受就是「阅读页无法操作」。
   * 2. `destroyWindow()` 失败后窗口还活着，但我们已把 `win` 置空。下次
   *    `show()` 会用同一个窗口名 `createSubWindow` → 同名冲突 → 创建失败，
   *    浮动条**再也显示不出来**。
   *
   * 移出屏幕两头都解决：视觉上消失，触摸也落在屏幕外。而且复用比重建快。
   * （API 26 的 `window.Window` 上没有 `hide()`，所以不能用它。）
   */
  static async hide(): Promise<void> {
    if (!AloudFloatWindow.visible) {
      return;
    }
    AloudFloatWindow.visible = false;
    AloudOriginalWindow.hide().catch((): void => {});
    const win: window.Window | null = AloudFloatWindow.win;
    if (win === null) {
      return;
    }
    try {
      await win.moveWindowTo(OFFSCREEN_X, OFFSCREEN_Y);
    } catch (raw) {
      hilog.warn(DOMAIN, TAG, 'hide (move offscreen) failed: %{public}s', JSON.stringify(raw));
    }
  }

  /** 彻底销毁（退出朗读时调一次，释放窗口资源） */
  static async destroy(): Promise<void> {
    const win: window.Window | null = AloudFloatWindow.win;
    AloudFloatWindow.visible = false;
    if (win === null) {
      return;
    }
    try {
      await win.destroyWindow();
      // 只有真销毁成功才清引用 —— 否则下次 show() 会拿同名去 create 而冲突
      AloudFloatWindow.win = null;
    } catch (raw) {
      hilog.warn(DOMAIN, TAG, 'destroy failed: %{public}s', JSON.stringify(raw));
      // 兜底：至少把它赶到屏幕外，别挡住主窗口的触摸
      try {
        await win.moveWindowTo(OFFSCREEN_X, OFFSCREEN_Y);
      } catch (e) {
      }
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
      // 系统拖动（startMoving）之后 posX/posY 不会自己更新，
      // 落盘前必须先从窗口读回真实位置，否则记住的还是拖动前的位置。
      const live: window.Window | null = AloudFloatWindow.win;
      if (live !== null) {
        AloudFloatWindow.syncPositionFromWindow(live);
      }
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
  /**
   * 让**系统**接管窗口拖动。
   *
   * 手动算坐标这条路走不通：`FingerInfo.globalX` 的真实单位/坐标系没法从
   * 文档确认（vp？px？相对窗口？），实测拖动不跟手；而 `event.offsetX` 在
   * 被拖动的窗口里同样不可靠。`startMoving()` 是窗口系统提供的原生拖动，
   * 由系统自己跟着手指走 —— 不存在坐标系换算，也不可能有反馈回路。
   *
   * 只对子窗口有效，且必须在触摸事件里调用。
   */
  static async startMoving(): Promise<void> {
    const win: window.Window | null = AloudFloatWindow.win;
    if (win === null) {
      hilog.warn(DOMAIN, TAG, 'startMoving: window is null');
      return;
    }
    try {
      const before: string = AloudFloatWindow.rectText(win);
      // ⚠ 拖动前必须临时可获焦。
      // 这个窗口平时设成 setWindowFocusable(false)（否则会抢走阅读页的输入
      // 焦点），但系统拖动要求窗口能接收焦点事件 —— 不可获焦时 startMoving
      // 直接不生效，表现就是「完全拖不动」。
      await win.setWindowFocusable(true);
      hilog.info(DOMAIN, TAG, 'startMoving: begin, before=%{public}s', before);
      await win.startMoving();
      const after: string = AloudFloatWindow.rectText(win);
      AloudFloatWindow.syncPositionFromWindow(win);
      hilog.info(DOMAIN, TAG, 'startMoving: done, after=%{public}s', after);
    } catch (raw) {
      const reason: ESObject = raw as ESObject;
      hilog.error(DOMAIN, TAG, 'startMoving failed: %{public}s', JSON.stringify(reason));
    } finally {
      try {
        await win.setWindowFocusable(false);
      } catch (e) {
      }
    }
  }

  /** 窗口矩形转字符串（日志用，避免 %f 这种不支持的格式符） */
  private static rectText(win: window.Window): string {
    try {
      const r: window.Rect = win.getWindowProperties().windowRect;
      return r.left + ',' + r.top + ' ' + r.width + 'x' + r.height;
    } catch (e) {
      return '(unreadable)';
    }
  }

  /** 拖动/系统移动后，把窗口真实位置同步到静态字段（供下次 show 与记忆使用） */
  private static syncPositionFromWindow(win: window.Window): void {
    try {
      const rect: window.Rect = win.getWindowProperties().windowRect;
      AloudFloatWindow.posX = rect.left;
      AloudFloatWindow.posY = rect.top;
    } catch (e) {
    }
  }

  /** 当前屏幕像素密度（诊断/换算用） */
  static currentDensity(): number {
    return AloudFloatWindow.density;
  }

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
