/**
 * 系统窗口外观（状态栏 / 导航条配色 + 应用深浅色模式）的唯一入口。
 *
 * 为什么需要这个文件：
 *   本工程的「深浅色」是应用内自己解析的（色板来自 ColorScheme，配色 token 走 AppStorage），
 *   系统完全不知道用户选了「强制深色」。于是会出现两类割裂：
 *     ① 系统条（顶部状态栏 / 底部手势条）还是浅色，页面已经是深色 —— 顶底两条白边；
 *     ② 应用色模式仍是 SYSTEM（系统浅色），Navigation 标题栏的沉浸光感材质、
 *        backgroundBlurStyle 的 `colorMode: SYSTEM` 全按「浅色」去模糊 ——
 *        深色页面上糊出一层灰白玻璃，与底部的深色胶囊完全不搭。
 *   根因都是「系统不知道应用选了深色」。这里把档位翻译成应用色模式并同步系统条，
 *   材质与系统控件就会跟着一致。
 *
 * 档位口径（与 viewmodel/SettingsViewModel.DarkModeSetting 同值，此处独立声明避免环依赖）：
 *   0 跟随系统 → COLOR_MODE_NOT_SET（交还系统）
 *   1 强制浅色 → COLOR_MODE_LIGHT
 *   2 强制深色 → COLOR_MODE_DARK
 *
 * ⚠ 色模式只能设在 ApplicationContext 上（window.Window 没有该接口），
 *   所以 UI 层不能自己拿 context —— 由 EntryAbility 启动时把 ApplicationContext 放进
 *   AppStorage，本类取用。
 */
import { window } from '@kit.ArkUI';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { Md3ColorScheme, ThemeTokens } from './ThemeTokens';

/** 解析后的深色布尔（SettingsViewModel 发布） */
const APP_DARK_MODE_KEY: string = 'appDarkMode';
/** 深浅色档位 0/1/2（SettingsViewModel 发布） */
export const APP_DARK_MODE_SETTING_KEY: string = 'appDarkModeSetting';
/** 主窗口 WindowStage（EntryAbility.onWindowStageCreate 写入） */
const MAIN_WINDOW_STAGE_KEY: string = 'mainWindowStage';
/** 应用上下文（EntryAbility.onCreate 写入，改色模式要用） */
const APP_CONTEXT_KEY: string = 'appContext';
/** 当前解析后的配色（主题页发布，与 HomePage/MainTabsPage 同源） */
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 档位（与 DarkModeSetting 顺序一致） */
const MODE_FOLLOW_SYSTEM: number = 0;
const MODE_LIGHT: number = 1;
const MODE_DARK: number = 2;

export class SystemChrome {
  /** EntryAbility 启动时登记应用上下文（幂等） */
  static setAppContext(ctx: common.ApplicationContext): void {
    AppStorage.setOrCreate<common.ApplicationContext>(APP_CONTEXT_KEY, ctx);
  }

  /** 档位 → 应用色模式 */
  static colorModeOf(setting: number): ConfigurationConstant.ColorMode {
    if (setting === MODE_DARK) {
      return ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    }
    if (setting === MODE_LIGHT) {
      return ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
    }
    return ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
  }

  /** 当前解析后的深浅色（未发布时按浅色） */
  static currentDark(): boolean {
    const v: boolean | undefined = AppStorage.get<boolean>(APP_DARK_MODE_KEY);
    return v === undefined ? false : v;
  }

  /** 当前深浅色档位（未发布时按跟随系统） */
  static currentSetting(): number {
    const v: number | undefined = AppStorage.get<number>(APP_DARK_MODE_SETTING_KEY);
    return v === undefined ? MODE_FOLLOW_SYSTEM : v;
  }

  /**
   * 系统条配色：与页面背景同色，避免出现异色条带。
   * 浅色取雪域灰（HarmonyOS 背景基色），深色取纯黑（规范：深色下一级/二级背景都是黑）。
   */
  static applySystemBar(win: window.Window, dark: boolean): void {
    // 必须用「当前选中的配色」而非默认配色：默认配色 background 与预设（如 GR）
    // 不同，导航条会被设成白色，与页面米白背景割裂成一条白矩形（真机实测）。
    const current: Md3ColorScheme | undefined =
      AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
    const scheme: Md3ColorScheme = current !== undefined
      ? current
      : ThemeTokens.forDark(dark);
    const bg: string = Md3ColorScheme.toRgbHex(scheme.background);
    const fg: string = Md3ColorScheme.toRgbHex(scheme.onBackground);
    win.setWindowSystemBarProperties({
      statusBarColor: bg,
      navigationBarColor: bg,
      statusBarContentColor: fg,
      navigationBarContentColor: fg,
    }).catch((e: Error): void => {
      console.warn('[SystemChrome] setWindowSystemBarProperties 失败: ' + e.message);
    });
  }

  /**
   * 把当前档位/深浅色应用到窗口：应用色模式 + 系统条。
   *
   * 色模式必须一并设：只改系统条颜色的话，应用仍是 SYSTEM 浅色，
   * Navigation 标题栏材质与 BlurStyle 依旧按浅色模糊（见文件头 ②）。
   */
  static applyAll(win: window.Window, setting: number, dark: boolean): void {
    const ctx: common.ApplicationContext | undefined =
      AppStorage.get<common.ApplicationContext>(APP_CONTEXT_KEY);
    if (ctx !== undefined && ctx !== null) {
      try {
        ctx.setColorMode(SystemChrome.colorModeOf(setting));
      } catch (raw) {
        // 少数设备/低版本不支持时忽略：系统条仍会同步，只是材质跟随系统
        console.warn('[SystemChrome] setColorMode 不受支持: ' + `${raw}`);
      }
    }
    SystemChrome.applySystemBar(win, dark);
  }

  /** 从 AppStorage 取主窗口后应用（拿不到窗口就静默跳过，调用点不用判空） */
  static sync(): void {
    const stage: window.WindowStage | undefined = AppStorage.get<window.WindowStage>(MAIN_WINDOW_STAGE_KEY);
    if (stage === undefined || stage === null) {
      return;
    }
    const setting: number = SystemChrome.currentSetting();
    const dark: boolean = SystemChrome.currentDark();
    stage.getMainWindow().then((win: window.Window): void => {
      SystemChrome.applyAll(win, setting, dark);
    }).catch((e: Error): void => {
      console.warn('[SystemChrome] getMainWindow 失败: ' + e.message);
    });
  }
}
