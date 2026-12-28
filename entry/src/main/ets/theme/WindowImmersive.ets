/**
 * 窗口沉浸（全屏）统一入口。
 *
 * 为什么需要它：SDK 里 `setWindowLayoutFullScreen(true)` 只让**布局**不避让系统条，
 * 并不会隐藏状态栏 / 导航条（见 .compiler/types/api/@ohos.window.d.ts 的说明）；
 * 真正隐藏必须再调 `setWindowSystemBarEnable([])`。只做前者的话，
 * 「沉浸模式」开了状态栏依然在 —— 这是阅读页 / 播放页都踩过的同一个坑。
 *
 * 进入与退出必须成对、且顺序相反：
 *   · 进入：布局全屏 → 隐藏系统条
 *   · 退出：恢复系统条 → 退出全屏布局
 * 反过来的话退出时内容会先跳一下再被系统条盖住。
 *
 * 偏好键统一用 `reader.immersive.b`（默认 1）：用户在文字阅读里关掉沉浸，
 * 漫画 / 音频 / 朗读页同样不再隐藏系统条，全局口径一致。
 */
import { window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { AppPrefs } from '../utils/AppPrefs';

/** 沉浸偏好键（与 ReaderPage / MangaReaderPage 共用） */
export const IMMERSIVE_PREF_KEY: string = 'reader.immersive.b';
/** 默认开启：进入阅读 / 播放即自动全屏沉浸 */
export const IMMERSIVE_PREF_DEFAULT: number = 1;
/**
 * 顶部避让高度（vp）：由 EntryAbility 在窗口就绪时写入并持续订阅。
 * 沉浸全屏（setWindowLayoutFullScreen(true) + 隐藏系统条）后页面不再自动避让
 * 系统条与挖孔，正文页按此值补 top padding（非沉浸时为 0，系统已自动避让）。
 * 计算口径与 tvbox-harmony 的 ScreenAdapter.getTopSafeAreaSync 一致：
 * 取 TYPE_SYSTEM 与 TYPE_CUTOUT 顶部高度的较大值。
 */
export const TOP_CUTOUT_INSET_KEY: string = 'topCutoutInsetVp';

/** avoidAreaChange 监听只装一次，常驻主窗口生命周期 */
let insetWatchInstalled: boolean = false;
let insetWindowRef: window.Window | null = null;
const onAvoidAreaChange = (data: window.AvoidAreaOptions): void => {
  if (data.type === window.AvoidAreaType.TYPE_SYSTEM
    || data.type === window.AvoidAreaType.TYPE_CUTOUT) {
    if (insetWindowRef !== null) {
      WindowImmersive.publishTopInset(insetWindowRef);
    }
  }
};

export class WindowImmersive {
  /** 读取当前窗口顶部避让高度（vp），并发布到 AppStorage */
  static publishTopInset(win: window.Window): void {
    try {
      const sys: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const cutout: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      const topPx: number = Math.max(sys.topRect.height, cutout.topRect.height);
      AppStorage.setOrCreate<number>(TOP_CUTOUT_INSET_KEY, topPx > 0 ? px2vp(topPx) : 0);
    } catch (raw) {
      console.warn('[WindowImmersive] 读取顶部避让区失败: ' + `${raw}`);
    }
  }

  /**
   * 订阅主窗口避让区变化（挖孔/状态栏显隐、折叠屏/旋转都会触发）。
   * 放在 EntryAbility.onWindowStageCreate 调一次即可，不需要页面各自注册/解绑。
   */
  static watchTopInset(win: window.Window): void {
    WindowImmersive.publishTopInset(win);
    if (insetWatchInstalled) {
      return;
    }
    insetWatchInstalled = true;
    insetWindowRef = win;
    try {
      win.on('avoidAreaChange', onAvoidAreaChange);
    } catch (raw) {
      console.warn('[WindowImmersive] 注册 avoidAreaChange 失败: ' + `${raw}`);
    }
  }
  /** 把沉浸态落到窗口；失败只打日志，不打断播放/阅读 */
  static apply(ctx: common.Context, on: boolean): void {
    window.getLastWindow(ctx).then((win: window.Window): void => {
      if (on) {
        const hiddenBars: Array<'status' | 'navigation'> = [];
        win.setWindowLayoutFullScreen(true)
          .catch((raw: ESObject): void => {
            console.error('[WindowImmersive] 布局全屏失败: ' + `${raw}`);
          });
        win.setWindowSystemBarEnable(hiddenBars)
          .catch((raw: ESObject): void => {
            console.error('[WindowImmersive] 隐藏系统条失败: ' + `${raw}`);
          });
      } else {
        const shownBars: Array<'status' | 'navigation'> = ['status', 'navigation'];
        // ⚠ 两条调用必须独立发出：链式 .then 时只要前一条在页面跳转瞬间被拒，
        // 后一条就永远不会执行，窗口会停留在全屏布局 → 所有目标页标题栏顶进状态栏。
        win.setWindowLayoutFullScreen(false)
          .catch((raw: ESObject): void => {
            console.error('[WindowImmersive] 退出全屏布局失败: ' + `${raw}`);
          });
        win.setWindowSystemBarEnable(shownBars)
          .catch((raw: ESObject): void => {
            console.error('[WindowImmersive] 恢复系统条失败: ' + `${raw}`);
          });
      }
    }).catch((raw: ESObject): void => {
      console.error('[WindowImmersive] 取窗口失败: ' + `${raw}`);
    });
  }

  /** 读取偏好并落地；返回解析出的开关值（读失败按默认开） */
  static loadAndApply(ctx: common.Context): Promise<boolean> {
    return AppPrefs.getNumber(ctx, IMMERSIVE_PREF_KEY, IMMERSIVE_PREF_DEFAULT)
      .then((v: number): boolean => {
        const on: boolean = v !== 0;
        WindowImmersive.apply(ctx, on);
        return on;
      })
      .catch((raw: ESObject): boolean => {
        console.error('[WindowImmersive] 读取沉浸设置失败: ' + `${raw}`);
        WindowImmersive.apply(ctx, true);
        return true;
      });
  }
}
