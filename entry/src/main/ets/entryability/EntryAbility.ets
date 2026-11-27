/**
 * Legado for HarmonyOS — 应用入口
 *
 * 职责（按执行顺序）：
 *   1. onCreate            —— 初始化数据库（DbProvider.init），失败也要放行到 UI（页面自己报错）
 *   2. onWindowStageCreate —— 沉浸式窗口 + 加载书架首页
 *   3. onForeground        —— 回到前台时刷新主题缓存（用户在系统里切了深色模式）
 *
 * 注意：这里**不做**业务逻辑。数据库初始化是唯一的副作用，因为
 * data/repository 的所有方法都依赖 DbProvider.getStore() 且它没 init 会直接抛
 * `DB_NOT_INITIALIZED`。除此之外页面各管各的。
 */

import { AbilityConstant, UIAbility, Want, common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { DbProvider } from '../data/db/DbProvider';
import { DEFAULT_COLOR_SCHEME_NAME, ColorSchemes } from '../theme/ColorScheme';
import { Md3ColorScheme } from '../theme/ThemeTokens';

const DOMAIN: number = 0x0e01;
const TAG: string = 'Legado';

/** 组件库（ui/*.ets）统一从这个键读主题色，见 docs/tech-debt.md */
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 配色名单独存这个键（appColorScheme 存的是 Md3ColorScheme 对象，不是名字） */
const APP_COLOR_SCHEME_NAME_KEY: string = 'appColorSchemeName';
/** 首页路由；main_pages.json 里必须存在同名条目 */
const HOME_PAGE: string = 'pages/BookshelfPage';

export default class EntryAbility extends UIAbility {
  /** 数据库是否初始化成功。失败时页面应展示可读错误，而不是白屏 */
  private dbReady: boolean = false;
  private dbError: string = '';

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'onCreate, launchReason=%{public}d', launchParam.launchReason);

    // 主题缓存先写好默认值：组件在页面首帧就会读它，不能等到异步初始化完成。
    // appColorScheme 存 Md3ColorScheme **对象**（页面 @StorageLink 按此类型读），
    // 配色名另存 appColorSchemeName —— 之前把 'GR' 字符串写进对象键，
    // 导致首帧 colors.* 全 undefined、换肤失效（P0-2）。
    AppStorage.setOrCreate<Md3ColorScheme>(APP_COLOR_SCHEME_KEY,
      ColorSchemes.forDark(false, DEFAULT_COLOR_SCHEME_NAME));
    AppStorage.setOrCreate<string>(APP_COLOR_SCHEME_NAME_KEY, DEFAULT_COLOR_SCHEME_NAME);

    // 数据库初始化放在这里（不是 onWindowStageCreate）：
    // 页面 build 期间就要查书架，早一点开始能少一次等待
    this.initDatabase(this.context);
  }

  /**
   * 打开数据库。故意**不**让失败中断启动：
   * 首次安装、存储满、数据库文件损坏都可能失败，此时应该让用户看到
   * 「数据库打不开」而不是应用闪退。
   */
  private async initDatabase(context: common.Context): Promise<void> {
    try {
      await DbProvider.init(context);
      this.dbReady = true;
      this.dbError = '';
      AppStorage.setOrCreate<boolean>('dbReady', true);
      AppStorage.setOrCreate<string>('dbError', '');
      hilog.info(DOMAIN, TAG, 'database ready');
    } catch (e) {
      const err = e as BusinessError;
      this.dbReady = false;
      this.dbError = `${err.code}: ${err.message}`;
      AppStorage.setOrCreate<boolean>('dbReady', false);
      AppStorage.setOrCreate<string>('dbError', this.dbError);
      hilog.error(DOMAIN, TAG, 'database init failed: %{public}s', this.dbError);
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent(HOME_PAGE, (err: BusinessError) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, 'loadContent ok');
    });

    // 沉浸式：阅读器需要贴边显示，状态栏透明 + 内容延伸
    windowStage.getMainWindow().then((win: window.Window) => {
      // 全屏布局：内容延伸到状态栏/导航栏区域，靠页面的 padding 自己避让
      win.setWindowLayoutFullScreen(true).catch((e: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'setWindowLayoutFullScreen failed: %{public}s', e.message);
      });
      // 系统条透明（0x00000000），页面上自己画背景
      win.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        navigationBarColor: '#00000000',
        statusBarContentColor: '#000000',
        navigationBarContentColor: '#000000',
      }).catch((e: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'setWindowSystemBarProperties failed: %{public}s', e.message);
      });
      // 保持屏幕常亮由阅读页按需开启（用户可能希望自动熄屏），这里不设
    }).catch((e: BusinessError) => {
      hilog.error(DOMAIN, TAG, 'getMainWindow failed: %{public}s', e.message);
    });
  }

  onForeground(): void {
    hilog.info(DOMAIN, TAG, 'onForeground');
    // 系统深浅色由 SettingsViewModel 订阅 AppStorage 自行重算色板并发布；
    // 这里**不要**再读写 appColorScheme（旧实现把对象当 string 读回又写回，
    // 每次回前台都把用户选好的整套配色覆盖成 'GR'）。
    // 数据库若首次初始化失败过，回到前台再试一次（用户可能刚清了空间）
    if (!this.dbReady) {
      this.initDatabase(this.context);
    }
  }

  onBackground(): void {
    hilog.info(DOMAIN, TAG, 'onBackground');
    // 阅读进度的落库由 ReadBookViewModel 自己节流处理（3 秒），这里不插手
  }

  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, TAG, 'onWindowStageDestroy');
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, 'onDestroy');
    // RdbStore 由 DbProvider 持有，进程退出由系统回收；这里不强关，
    // 否则热启动（onCreate 重入）会拿到已关闭的 store
  }

  onNewIntent(want: Want): void {
    // 书架页可能通过桌面快捷方式直达某本书：把参数放进 AppStorage，由页面读取
    const bookUrl: string | undefined = want.parameters?.bookUrl as string | undefined;
    if (bookUrl !== undefined && bookUrl.length > 0) {
      AppStorage.setOrCreate<string>('pendingOpenBookUrl', bookUrl);
      hilog.info(DOMAIN, TAG, 'onNewIntent open book: %{public}s', bookUrl);
    }
  }
}
