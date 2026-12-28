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

import { PrefsSettingsStore } from '../utils/PrefsSettingsStore';
import { SettingsViewModel } from '../viewmodel/SettingsViewModel';
import { setSourceCache, setSourceJsRuntime } from '../core/BaseSource';
import { PersistentSourceCache } from '../data/cache/PersistentSourceCache';
import { SOURCE_JS_RUNTIME } from '../rule/js/SourceJsRuntimeImpl';
import { AppPrefs, PREF_JS_HEAVY_SOURCES } from '../utils/AppPrefs';
import { setStepLimit, stepLimitFor, MAX_STEPS } from '../rule/js/interp/JsInterp';
import {
  installCrashHandler, setCrashContext, setCrashScene, loadSettingIntoFlag
} from '../service/CrashRecorder';
import { CrashContext } from '../core/CrashLog';
import { AbilityConstant, UIAbility, Want, common, bundleManager } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { router } from '@kit.ArkUI';
import { BrowserLauncher } from '../rule/js/BrowserLauncher';
import { AsyncOpRegistry } from '../rule/js/AsyncOpHost';
import { WebViewAsyncOpResolver } from '../service/WebViewAsyncOpResolver';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AutoBackupService, AutoBackupTrigger } from '../backup/AutoBackupService';
import { AloudFloatOverlay } from '../ui/AloudFloatOverlay';
import { AudioFloatOverlay } from '../ui/AudioFloatOverlay';
import { window } from '@kit.ArkUI';
import { AloudFloatWindow } from '../playback/AloudFloatWindow';
import { BusinessError } from '@kit.BasicServicesKit';
import { DbProvider } from '../data/db/DbProvider';
import { SourceSelfCheck } from '../service/SourceSelfCheck';
import { TtsEngineStore } from '../playback/TtsEngineStore';
import { CoverAlbumRuntime } from '../service/CoverAlbumRuntime';
import { TtsEngine } from '../readaloud/TtsEngine';
import { SystemTtsEngine } from '../readaloud/SystemTtsEngine';
import { DEFAULT_COLOR_SCHEME_NAME, ColorSchemes } from '../theme/ColorScheme';
import { Md3ColorScheme } from '../theme/ThemeTokens';
import { SystemChrome } from '../theme/SystemChrome';
import { FileUtils } from '../utils/FileUtils';
import { CookieStore } from '../net/CookieStore';
import { SourceCacheStore } from '../rule/engine/SourceCacheStore';
import { SyncHttp, SyncHttpResult } from '../utils/SyncHttp';
import { initAppLogger, i as logInfo } from '../service/AppLogger';
import { SettingsBridge, KEY_CACHE_DIR_NAME } from '../utils/SettingsBridge';
import { MaterialPrefs } from '../theme/MaterialPrefs';
import { ImmersiveMaterialConfig, MaterialGlobalConfig } from '../theme/ImmersiveMaterialConfig';
import { setShelfTocPrefetcher } from '../service/ShelfTocPrefetchRegistry';
import { DefaultShelfTocPrefetcher } from '../service/ShelfTocPrefetcher';
import { showLaunchNotices } from '../utils/LaunchNotice';
import { initAppIcon } from '../utils/AppIconManager';
import { WindowImmersive } from '../theme/WindowImmersive';
import { RuleSubPuller } from '../service/RuleSubPuller';

const DOMAIN: number = 0x0e01;
const TAG: string = 'Legado';

/** 组件库（ui/*.ets）统一从这个键读主题色，见 docs/tech-debt.md */
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 配色名单独存这个键（appColorScheme 存的是 Md3ColorScheme 对象，不是名字） */
const APP_COLOR_SCHEME_NAME_KEY: string = 'appColorSchemeName';
/** 深色态键（与 viewmodel/SettingsViewModel 的 APP_DARK_MODE_KEY 同值；此处独立声明避免环依赖） */
const APP_DARK_MODE_KEY: string = 'appDarkMode';
/** 首页路由；main_pages.json 里必须存在同名条目 */
const HOME_PAGE: string = 'pages/MainTabsPage';

export default class EntryAbility extends UIAbility {
  /** 主窗口引用（onForeground 里重设系统条配色要用） */
  private mainWindow: window.Window | null = null;
  /** 数据库是否初始化成功。失败时页面应展示可读错误，而不是白屏 */
  private dbReady: boolean = false;
  private dbError: string = '';

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // 应用上下文先登记：改「应用色模式」（强制深色时让系统材质/弹窗也变深）只能从
    // ApplicationContext 走，UI 层没有这个句柄（见 theme/SystemChrome.ets）
    SystemChrome.setAppContext(this.context.getApplicationContext());

    // 新加入书架但没带目录的书：注册「后台补目录」的平台实现。
    // 注册中心零依赖，数据层只认接口，避免 BookRepository ↔ BookInfoViewModel 成环。
    // 补目录是 fire-and-forget，失败不影响加书架，见 ShelfTocPrefetchRegistry。
    setShelfTocPrefetcher(new DefaultShelfTocPrefetcher());

    // 书源脚本的 java.startBrowser：把「打开登录页」这件事注册给 UI 层
    // （规则引擎不 import ArkUI，方向是 UI → rule，见 BrowserLauncher 注释）
    BrowserLauncher.register((url: string, title: string): void => {
      router.pushUrl({
        url: 'pages/WebViewPage',
        params: { url: url, title: title }
      }).catch((raw: ESObject): void => {
        console.warn('[EntryAbility] 打开登录页失败: ' + `${raw}`);
      });

    });

    // 规则里的 java.webView 族：注册 WebView 实现（规则层只认 AsyncOpResolver 接口）
    AsyncOpRegistry.register(new WebViewAsyncOpResolver());

    // 冷启动也要接 bookUrl：从桌面快捷方式直接打开某本书时，want 是从 onCreate
    // 进来的，根本不会走 onNewIntent —— 只在那儿处理等于冷启动必丢参数。
    this.stashBookUrl(want);
    // 系统深链同理：浏览器点 legado:// 时也可能是冷启动
    this.stashImportUri(want);

    // 书源层的 JS 求值入口（getHeaderMap 的 @js 头规则 / login 脚本 / jsLib）。
    // 不注册时 BaseSource.evalJS 会抛 NOT_IMPLEMENTED，那些书源请求头会静默丢失。
    setSourceJsRuntime(SOURCE_JS_RUNTIME);

    // 「允许重计算书源」：启动即应用，否则用户开了开关、重启后直接搜索仍按 20 万步跑，
    // 那些纯 JS 算签名的源又会判死循环（设置页只在进页面时才应用一次）。
    const heavyCtx: common.UIAbilityContext = this.context;
    AppPrefs.getNumber(heavyCtx, PREF_JS_HEAVY_SOURCES, 0).then((v: number): void => {
      setStepLimit(stepLimitFor(v > 0));
    }).catch((): void => {
      setStepLimit(MAX_STEPS);
    });

    // 系统朗读引擎工厂注入：TtsEngineStore 刻意不 import CoreSpeechKit（它要能被 Node 测），
    // 由这里把「平台实现」交给它。注入点必须在任何朗读入口之前，所以放在 onCreate。
    TtsEngineStore.systemEngineFactory = (): TtsEngine => SystemTtsEngine.shared();

    // 书源缓存落盘。这一句长期缺失：setSourceCache 全仓从未被调用过，
    // gCache 一直是 MemorySourceCache —— 书源的登录头 / cookie / userInfo /
    // sourceVariable（BaseSource 里共 13 处读写）进程一退全没，用户表现为
    // 「登录过的书源重启又要重新登录」。
    // 异步注入：BaseSource 的缓存契约是同步的，这里只能接受「创建完再挂上」。
    PersistentSourceCache.create(this.context).then((cache: PersistentSourceCache): void => {
      setSourceCache(cache);
      hilog.info(DOMAIN, TAG, '书源缓存已落盘，预加载 %{public}d 条', cache.size());
    }).catch((raw: Object): void => {
      // 失败退化为纯内存缓存，等价于修复前的行为，不影响启动
      console.warn('[EntryAbility] 书源缓存落盘失败，退化为内存缓存: ' + `${raw}`);
    });

    // 崩溃捕获：捕获 JS 未捕获异常写本机记录（沙箱 filesDir/crashes/），不上报。
    // 注册后崩溃不会自动退出应用，所以必须尽早装 —— 晚装就漏掉启动期崩溃。
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      setCrashContext(new CrashContext(info.versionName, deviceInfo.productModel,
        `${deviceInfo.osFullName}`, ''));
    } catch (raw) {
      console.warn('[EntryAbility] 读取版本/设备信息失败（崩溃记录将缺少这些字段）: ' + raw);
    }
    setCrashScene('启动');
    // 读「禁用崩溃记录」开关（默认开）。设置页切换时也会立即生效，不必重启。
    loadSettingIntoFlag(this.context).catch((e: Error): void => {
      console.warn('[EntryAbility] 读崩溃记录开关失败: ' + e.message);
    });
    installCrashHandler();
    // 应用图标选择尽早读盘写入 AppStorage('appIconId')：
    // 冷启动闪屏 SplashOverlay 用 @StorageLink 绑定它，比页面 aboutToAppear 更早
    // 才能让闪屏首帧就显示用户选中的图标（系统 startWindowIcon 是静态资源，已改透明）。
    initAppIcon(this.context).catch((e: Error): void => {
      hilog.warn(DOMAIN, TAG, 'initAppIcon failed: %{public}s', e.message);
    });

    // 翻页动画档位：preferences 落盘（AppStorage 只是进程内镜像）
    // 0 覆盖 / 1 滑动 / 2 视差 / 3 淡入淡出 / 4 滚动 / 5 无动画
    AppStorage.setOrCreate('readerPageFlipMode', 0);
    hilog.info(DOMAIN, TAG, 'onCreate, launchReason=%{public}d', launchParam.launchReason);

    // ── 书源解析全链路自检（真机自动化测试入口）──
    // 触发方式：
    //   hdc shell aa start -b com.hermes.legado -a EntryAbility --ps selfcheck 40 --ps keyword 斗破
    // 为什么走 want 参数而不是 UI 按钮：真机上的 hdc 点击注入会被前台应用抢走，
    // 批量跑几十个源的链路只能这样从外部拉起来。
    this.maybeStartSelfCheck(want);
    // native 同步 HTTP 可用性探测：决定 java.ajax 能否走 https。
    // 这条日志在真机上用于确认走了 libcurl 还是 raw socket 回退。
    try {
      hilog.info(DOMAIN, TAG, '[SYNCHTTP] tls=%{public}s', `${SyncHttp.isTlsAvailable()}`);
      // 换行压成 | ，否则 hilog 只显示第一行，看不到后面的探测结果
      const report: string = SyncHttp.probe().replace(/\n/g, ' | ');
      hilog.info(DOMAIN, TAG, '[SYNCHTTP] probe=%{public}s', report);
    } catch (e) {
      const err = e as Error;
      hilog.error(DOMAIN, TAG, '[SYNCHTTP] probe failed: %{public}s', err.message);
    }

    // 主题缓存先写好默认值：组件在页面首帧就会读它，不能等到异步初始化完成。
    // appColorScheme 存 Md3ColorScheme **对象**（页面 @StorageLink 按此类型读），
    // 配色名另存 appColorSchemeName —— 之前把 'GR' 字符串写进对象键，
    // 导致首帧 colors.* 全 undefined、换肤失效（P0-2）。
    AppStorage.setOrCreate<Md3ColorScheme>(APP_COLOR_SCHEME_KEY,
      ColorSchemes.forDark(false, DEFAULT_COLOR_SCHEME_NAME));
    AppStorage.setOrCreate<string>(APP_COLOR_SCHEME_NAME_KEY, DEFAULT_COLOR_SCHEME_NAME);

    // 沙箱目录必须在任何页面用 filesDir/cacheDir 之前注入（根治 Permission denied）：
    // 之前只在 BookInfoPage/FileManagePage 各自兜底，ImportLocalPage 漏掉后
    // filesDir() 返回空串 → mkdirSync('/books') → 选择文件失败：Permission denied。
    FileUtils.initWithContext(this.context);

    // CookieStore 必须在任何网络请求（目录/正文/搜索）之前初始化：
    // 未初始化时请求不带 cookie，需 cookie 的站点返回错误页 → 目录解析为空。
    // 实测日志：「CookieStore 未初始化：请先调用 CookieStore.init(context)」。
    try {
      CookieStore.init(this.context);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'CookieStore init failed: %{public}s', `${e}`);
    }

    // 书源 cache（@js 里的 cache.*）落盘：绑定 Context 后异步载入已存数据。
    // 必须在任何书源解析之前完成绑定，否则脚本写的值只留在内存、重启就丢。
    try {
      SourceCacheStore.attach(this.context);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'SourceCacheStore attach failed: %{public}s', `${e}`);
    }

    // 设置落盘：预读 preferences 到内存缓存（SettingsStore 是同步接口，必须先加载）
    // 读完把翻页档位广播到 AppStorage，阅读页的 @StorageLink 会自动更新
    PrefsSettingsStore.init(this.context)
      .then((): void => {
        // 缓存目录名（other.cacheDirName）：重启生效，必须在任何页面读 cacheDir 之前应用
        FileUtils.setCacheDirName(SettingsBridge.text(KEY_CACHE_DIR_NAME, 'cache'));
        // 设置全部落盘在 preferences 里：启动即加载并应用，否则主题/翻页等重启就回默认
        const vm: SettingsViewModel = new SettingsViewModel(new PrefsSettingsStore());
        vm.load();
        vm.applyTheme();
        // 冷启动时窗口可能还没建好，sync() 会静默跳过；建好后 onWindowStageCreate 会再来一次
        SystemChrome.sync();
        AppStorage.setOrCreate('readerPageFlipMode', vm.pageFlipIndex());
        // 详细日志（lab.verboseLog）依赖已加载的设置缓存，必须在 init 之后启动
        void initAppLogger().then((): void => {
          logInfo('EntryAbility', 'AppLogger ready');
        });
      })
      .catch((): void => {
      });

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
      CoverAlbumRuntime.refresh(this.context).catch((): void => {
      });
      this.runRuleSubAutoUpdate();
    } catch (e) {
      const err = e as BusinessError;
      this.dbReady = false;
      this.dbError = `${err.code}: ${err.message}`;
      AppStorage.setOrCreate<boolean>('dbReady', false);
      AppStorage.setOrCreate<string>('dbError', this.dbError);
      hilog.error(DOMAIN, TAG, 'database init failed: %{public}s', this.dbError);
    }
  }

  /**
   * 若 want 里带 selfcheck 参数，就后台跑一遍书源解析全链路自检。
   *
   * 参数：
   *   selfcheck  要测的源数量（缺省 40；传 0 表示全部）
   *   keyword    搜索关键词（缺省「斗破」）
   *
   * 刻意延后 3 秒启动：数据库初始化是异步的，且要给 UI 让出启动期的资源，
   * 否则日志里会混进一堆启动阶段的其他输出，不好看结果。
   */
  private maybeStartSelfCheck(want: Want): void {
    const params: Record<string, Object> | undefined = want.parameters;
    if (params === undefined) {
      return;
    }
    const flag: Object | undefined = params['selfcheck'];
    if (flag === undefined) {
      return;
    }
    let limit: number = 40;
    const limitRaw: Object | undefined = params['selfcheck'];
    if (limitRaw !== undefined) {
      const parsed: number = parseInt(`${limitRaw}`, 10);
      if (!isNaN(parsed) && parsed >= 0) {
        limit = parsed;
      }
    }
    const kwRaw: Object | undefined = params['keyword'];
    const keyword: string = kwRaw === undefined ? '斗破' : `${kwRaw}`;
    const seedRaw: Object | undefined = params['seed'];
    const seedUrl: string = seedRaw === undefined ? '' : `${seedRaw}`;
    hilog.info(DOMAIN, TAG, '[SELFCHECK] 收到自检请求 limit=%{public}d keyword=%{public}s', limit, keyword);
    // onCreate 阶段 setTimeout 不保证执行（实测回调根本不跑），
    // 所以这里只记参数，真正的启动放到 onWindowStageCreate 之后。
    this.pendingSelfCheckLimit = limit;
    this.pendingSelfCheckKeyword = keyword;
    this.pendingSelfCheckSeed = seedUrl;
  }

  /** 待启动的自检参数（-1 = 没有） */
  private pendingSelfCheckLimit: number = -1;
  private pendingSelfCheckKeyword: string = '';
  private pendingSelfCheckSeed: string = '';

  /** 窗口就绪后再跑自检，确保 DB 已 init、UI 已挂载 */
  private launchPendingSelfCheck(): void {
    const limit: number = this.pendingSelfCheckLimit;
    if (limit < 0) {
      return;
    }
    const keyword: string = this.pendingSelfCheckKeyword;
    this.pendingSelfCheckLimit = -1;
    this.pendingSelfCheckKeyword = '';
    hilog.info(DOMAIN, TAG, '[SELFCHECK] 开始执行 limit=%{public}d', limit);
    const seed: string = this.pendingSelfCheckSeed;
    this.pendingSelfCheckSeed = '';
    SourceSelfCheck.run(limit, keyword, seed, this.context).then((sm) => {
      hilog.info(DOMAIN, TAG, '[SELFCHECK] 完成：%{public}s', sm.line());
    }).catch((e: Error): void => {
      hilog.error(DOMAIN, TAG, '[SELFCHECK] 未捕获异常：%{public}s', e.message);
    });
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // 朗读浮动条要开应用内子窗口，需要 windowStage。
    // 放 AppStorage 而不是搞个全局单例：子窗口的显示/隐藏都由 UI 层触发。
    AppStorage.setOrCreate<window.WindowStage>('mainWindowStage', windowStage);
    // 读一次浮动胶囊上次停靠的位置（用户拖到哪，下次就还在哪）。
    // 放这里而不是浮动条页面里：show() 之前就要知道位置，否则会先在默认
    // 右下角闪一下再跳过去。
    AloudFloatWindow.loadSavedPosition(this.context).catch((): void => {
    });

    // 沉浸材质用户配置：原来只在「自定义主题」页里 load，
    // 也就是冷启动时永远走 defaults()（= 开启），用户在设置页关掉后重启又变回开启，
    // 而先进设置页再返回其它页面又会突然全变纯色 —— 行为看着随机。
    // 这里在 UI 起来之前统一 load 一次，AppStorage 里就是落盘的真实值。
    MaterialPrefs.load(this.context).then((cfg: MaterialGlobalConfig): void => {
      hilog.info(DOMAIN, TAG, 'material prefs loaded: enabled=%{public}s state=%{public}s level=%{public}s',
        `${cfg.enabled}`, ImmersiveMaterialConfig.appMaterialState(),
        ImmersiveMaterialConfig.deviceLevelLabel());
    }).catch((e: BusinessError): void => {
      hilog.warn(DOMAIN, TAG, 'material prefs load failed: %{public}s', e.message);
    });

    windowStage.loadContent(HOME_PAGE, (err: BusinessError) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, 'loadContent ok');
    });

    // 窗口与系统条：**不做**全屏布局。
    // 真机实测：setWindowLayoutFullScreen(true) 会让页面内容顶到状态栏下方，
    // 标题与状态栏图标重叠、右侧「排序/搜索」等入口被状态栏盖住看不见。
    // 全屏布局要求每个页面自己避让安全区（padding），本工程 11 个页面均未实现，
    // 因此改为让系统自动避让（内容从系统条下方开始），系统条用页面背景色保持视觉连续。
    // 需要真正沉浸的页面（如阅读器）可在进入时自行调用 setWindowLayoutFullScreen(true)。
    windowStage.getMainWindow().then((win: window.Window) => {
      this.mainWindow = win;
      win.setWindowLayoutFullScreen(false).catch((e: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'setWindowLayoutFullScreen failed: %{public}s', e.message);
      });
      EntryAbility.applyChrome(win);
      // 朗读胶囊的全局浮层：拿**主窗口**的 UIContext 挂到应用级 OverlayManager。
      //
      // ⚠ 必须在这里挂，不能放在 loadContent 回调里用 getMainWindowSync()：
      // 那个回调触发时窗口上下文还没真正就绪，取到的 UIContext 里挂 overlay
      // 不会报错、但浮层永远出不来（表现为「所有页面都看不到胶囊」）。
      try {
        AloudFloatOverlay.attach(win.getUIContext());
        hilog.info(DOMAIN, TAG, 'AloudFloatOverlay attached');
      } catch (raw) {
        hilog.error(DOMAIN, TAG, 'AloudFloatOverlay attach failed: %{public}s', JSON.stringify(raw));
      }
      // 音频书浮动胶囊：同朗读浮层，挂应用级 OverlayManager
      try {
        AudioFloatOverlay.attach(win.getUIContext());
        hilog.info(DOMAIN, TAG, 'AudioFloatOverlay attached');
      } catch (raw) {
        hilog.error(DOMAIN, TAG, 'AudioFloatOverlay attach failed: %{public}s', JSON.stringify(raw));
      }
      // 记录系统条高度：供后续需要真沉浸（贴边显示）的页面自行加 padding 使用
      try {
        const sys: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
        AppStorage.setOrCreate<number>('statusBarHeightVp', px2vp(sys.topRect.height));
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'getWindowAvoidArea 不可用，跳过系统条高度记录');
      }
      // 订阅顶部避让区（系统条 + 挖孔）：全屏沉浸时阅读页正文据此避让打孔屏
      WindowImmersive.watchTopInset(win);
      // 版本升级后首次启动弹出当前版本更新说明（按版本号落盘，仅弹一次）。
      // 内部会等启动闪屏结束再弹，避免自定义弹窗盖住闪屏。
      showLaunchNotices(win.getUIContext(), this.context)
        .catch((e: Error): void => {
          hilog.warn(DOMAIN, TAG, 'showLaunchNotices failed: %{public}s', e.message);
        });
      // 保持屏幕常亮由阅读页按需开启（用户可能希望自动熄屏），这里不设
    }).catch((e: BusinessError) => {
      hilog.error(DOMAIN, TAG, 'getMainWindow failed: %{public}s', e.message);
    });
    // 窗口已就绪 + DB 已 init，这时跑自检才可靠
    this.launchPendingSelfCheck();
  }

  /** 当前是否深色（SettingsViewModel 写 appDarkMode；未初始化按浅色） */
  private static currentDark(): boolean {
    const v: boolean | undefined = AppStorage.get<boolean>(APP_DARK_MODE_KEY);
    return v === undefined ? false : v;
  }

  /**
   * 系统条配色 + 窗口深浅色模式（逻辑在 theme/SystemChrome：窗口色模式不设的话，
   * 「强制深色 + 系统浅色」时顶栏材质按浅色模糊，和底部深色胶囊明显不搭）。
   */
  private static applyChrome(win: window.Window): void {
    SystemChrome.applyAll(win, SystemChrome.currentSetting(), EntryAbility.currentDark());
  }

  onForeground(): void {
    hilog.info(DOMAIN, TAG, 'onForeground');
    // 前后台状态发布给 UI（浮动条的封面自转要据此停/启：
    // 后台播放时界面不可见，50ms 一次改 @State 是纯无谓的 CPU/电量消耗）
    AppStorage.setOrCreate<boolean>('appForeground', true);
    // 用户可能在系统设置里切了深浅色：同步系统条配色 + 窗口色模式
    if (this.mainWindow !== null) {
      EntryAbility.applyChrome(this.mainWindow);
    }
    // 系统深浅色由 SettingsViewModel 订阅 AppStorage 自行重算色板并发布；
    // 这里**不要**再读写 appColorScheme（旧实现把对象当 string 读回又写回，
    // 每次回前台都把用户选好的整套配色覆盖成 'GR'）。
    // 数据库若首次初始化失败过，回到前台再试一次（用户可能刚清了空间）
    if (!this.dbReady) {
      this.initDatabase(this.context);
    } else {
      this.runRuleSubAutoUpdate();
    }
  }

  /** 规则订阅自动更新：距上次更新 >= 24h 且开启 autoUpdate 的订阅在启动/回前台时拉一次 */
  private runRuleSubAutoUpdate(): void {
    if (!this.dbReady) {
      return;
    }
    try {
      const store = DbProvider.getStore();
      RuleSubPuller.runAutoUpdateIfDue(store).then((count: number) => {
        if (count > 0) {
          hilog.info(DOMAIN, TAG, 'ruleSub autoUpdate: %{public}d 个订阅已更新', count);
        }
      }).catch((raw: ESObject): void => {
        hilog.warn(DOMAIN, TAG, 'ruleSub autoUpdate err: %{public}s', `${raw}`);
      });
    } catch (raw) {
      hilog.warn(DOMAIN, TAG, 'ruleSub autoUpdate err: %{public}s', `${raw}`);
    }
  }

  onBackground(): void {
    hilog.info(DOMAIN, TAG, 'onBackground');
    AppStorage.setOrCreate<boolean>('appForeground', false);
    // 书源 cache 的落盘是 800ms 防抖的：进后台立刻刷一次，
    // 否则用户看完一章马上切走、进程被回收，最后那批 cache.put 就丢了
    // （典型后果：书源记的设备 ID / 签到标记丢失，下次要重新初始化）
    SourceCacheStore.flushNow()
      .catch((raw: ESObject): void => { hilog.info(DOMAIN, TAG, 'cache flush err: ' + `${raw}`); });
    // 阅读进度的落库由 ReadBookViewModel 自己节流处理（3 秒），这里不插手
    // 退出 App 自动备份（机会触发，参考 upstream legado MainActivity.onDestroy）
    AutoBackupService.run(this.context, AutoBackupTrigger.APP_EXIT)
      .then((out): void => { hilog.info(DOMAIN, TAG, 'autoBackup(exit): ' + out.message); })
      .catch((raw: ESObject): void => { hilog.info(DOMAIN, TAG, 'autoBackup(exit) err: ' + `${raw}`); });
  }

  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, TAG, 'onWindowStageDestroy');
    // 主窗口栈要销毁了，浮动条子窗口跟着真销毁一次（平时 hide() 只是移出屏幕，
    // 靠这里收尾）。失败无所谓 —— 进程没了窗口也会被系统回收。
    AloudFloatWindow.destroy().catch((): void => {
    });
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, 'onDestroy');
    // RdbStore 由 DbProvider 持有，进程退出由系统回收；这里不强关，
    // 否则热启动（onCreate 重入）会拿到已关闭的 store
  }

  onNewIntent(want: Want): void {
    this.stashBookUrl(want);
    this.stashImportUri(want);
  }

  /**
   * 把 want 里的 bookUrl 暂存到 AppStorage，由书架页消费后打开书籍详情。
   *
   * 两个入口都必须走这里：onCreate（冷启动）和 onNewIntent（应用已在运行）。
   * 只处理 onNewIntent 时，桌面快捷方式冷启动会静默丢参数 —— 之前这个
   * AppStorage 键只写不读，等于假装支持深链，已由书架页补上消费方。
   */
  private stashBookUrl(want: Want): void {
    // ⚠ 服务卡片 postCardAction({params:{...}}) 的官方传参形态：
    //   整个 params 被序列化成 JSON 字符串放进 want.parameters.params，
    //   而不是散在 want.parameters.bookUrl / .target。
    //   之前只读后者，永远拿到 undefined → 卡片点击后什么都没发生。
    // 兼容两种形态：卡片 router(params) + 普通深链（直接 want.parameters.bookUrl）。
    let bookUrl: string = '';
    let target: string = '';
    const packed: string | undefined = want.parameters?.params as string | undefined;
    if (packed !== undefined && packed.length > 0) {
      try {
        const obj: Record<string, Object> = JSON.parse(packed) as Record<string, Object>;
        const u: Object | undefined = obj['bookUrl'];
        const t: Object | undefined = obj['target'];
        if (typeof u === 'string') {
          bookUrl = u as string;
        }
        if (typeof t === 'string') {
          target = t as string;
        }
      } catch (raw) {
        hilog.warn(DOMAIN, TAG, '卡片 params 解析失败: %{public}s', `${raw}`);
      }
    }
    if (bookUrl.length === 0) {
      const direct: string | undefined = want.parameters?.bookUrl as string | undefined;
      if (direct !== undefined) {
        bookUrl = direct;
      }
      const directTarget: string | undefined = want.parameters?.target as string | undefined;
      if (directTarget !== undefined) {
        target = directTarget;
      }
    }
    if (bookUrl.length > 0) {
      // 顺序关键：先写「卡片续读」标记，再写 pendingOpenBookUrl。
      // pendingOpenBookUrl 是 BookshelfPage 的 @StorageLink + @Watch，一写入就
      // 同步触发消费；标记还是上一次的 false 会走普通深链分支（落书籍详情）。
      AppStorage.setOrCreate<boolean>('widgetContinueRead', target === 'continue_read');
      AppStorage.setOrCreate<string>('pendingOpenBookUrl', bookUrl);
      // 时间戳令牌：卡片只显示一本书，重复点同一本时 pendingOpenBookUrl 值不变，
      // @StorageLink 的 @Watch 不会触发 → 第二次点击没反应。时间戳每次必变，
      // 用它作独立信号强制书架页消费（TocPage 的 playerPendingTs 同款模式）。
      AppStorage.setOrCreate<number>('widgetNavTs', Date.now());
      hilog.info(DOMAIN, TAG, '待打开书籍: %{public}s，卡片续读=%{public}s',
        bookUrl, target === 'continue_read' ? 'true' : 'false');
    }
  }

  /**
   * 把 want.uri 里的 legado:// / yuedu:// 深链暂存到 AppStorage，由书架页转交在线导入页。
   *
   * 为什么不在 Ability 里直接 router.pushUrl：UIAbility 没有页面栈上下文，
   * Stage 模型下要拿 windowStage 再取 UIContext，容易在冷启动首帧时拿不到。
   * 交给已在首屏的书架页消费更稳（它本来就在消费 pendingOpenBookUrl）。
   *
   * 只收这两个 scheme：系统可能把任意 viewData want 送进来（比如 http 链接被
   * 错误路由），那些不该触发导入流程。
   */
  private stashImportUri(want: Want): void {
    const uri: string = want.uri === undefined || want.uri === null ? '' : `${want.uri}`;
    if (uri.length === 0) {
      return;
    }
    const lower: string = uri.toLowerCase();
    if (!lower.startsWith('legado://') && !lower.startsWith('yuedu://')) {
      return;
    }
    AppStorage.setOrCreate<string>('pendingImportUri', uri);
    hilog.info(DOMAIN, TAG, '待处理导入链接: %{public}s', uri);
  }
}
