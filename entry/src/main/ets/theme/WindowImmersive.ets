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

export class WindowImmersive {
  /** 把沉浸态落到窗口；失败只打日志，不打断播放/阅读 */
  static apply(ctx: common.Context, on: boolean): void {
    window.getLastWindow(ctx).then((win: window.Window): void => {
      if (on) {
        const hiddenBars: Array<'status' | 'navigation'> = [];
        win.setWindowLayoutFullScreen(true)
          .then((): Promise<void> => win.setWindowSystemBarEnable(hiddenBars))
          .catch((raw: ESObject): void => {
            console.error('[WindowImmersive] 进入沉浸失败: ' + `${raw}`);
          });
      } else {
        const shownBars: Array<'status' | 'navigation'> = ['status', 'navigation'];
        win.setWindowSystemBarEnable(shownBars)
          .then((): Promise<void> => win.setWindowLayoutFullScreen(false))
          .catch((raw: ESObject): void => {
            console.error('[WindowImmersive] 退出沉浸失败: ' + `${raw}`);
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
