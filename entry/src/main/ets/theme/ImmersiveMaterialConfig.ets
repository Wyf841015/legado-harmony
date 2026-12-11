/**
 * 迁移自 legado: app/src/main/java/io/legado/app/ui/theme/HazeStyle.kt
 *              + ui/theme/MiuixBarEffects.kt（栏体毛玻璃参数）
 *              + ui/theme/AppBackground.kt（面板半透明底色）
 * 差异：
 *   · Compose 侧 haze / Miuix 栏体模糊只能给「模糊半径 + 底色 + 透明度」，没有系统级材质层；
 *     鸿蒙 API 26（HarmonyOS 7.0）提供 @ohos.arkui.uiMaterial 的沉浸材质（液态玻璃），
 *     因此这里把「哪些界面用材质、用多厚、低算力怎么降级」整理成纯数据配置
 *   · 声明已核对：.compiler/types/api/@ohos.arkui.uiMaterial.d.ts
 *       ImmersiveStyle{ULTRA_THIN=0,THIN=1,REGULAR=2,THICK=3,ULTRA_THICK=4}
 *       MaterialLevel{EXQUISITE=0,GENTLE=1,SMOOTH=2}
 *       isImmersiveMaterialSupported() / getGlobalMaterialLevel() / class ImmersiveMaterial
 *   · 本文件只含数据与纯函数：不 import 任何 ArkUI 组件、不含 struct，也不碰 @Builder
 *
 * 用法（页面侧只读配置）：
 *   if (ImmersiveMaterialConfig.enabled(GlassScene.READER_MENU)) {
 *     Row().systemMaterial(ImmersiveMaterialConfig.material(GlassScene.READER_MENU))
 *   } else {
 *     Row().backgroundColor(ImmersiveMaterialConfig.fallbackColor(eq, scheme))
 *   }
 */
import uiMaterial from '@ohos.arkui.uiMaterial';
import { Md3ColorScheme } from './ThemeTokens';
import { MaterialPrefs } from './MaterialPrefs';

/** 深色态在 AppStorage 的键（与 viewmodel/SettingsViewModel 的 APP_DARK_MODE_KEY 同值，此处独立声明避免环依赖） */
const APP_DARK_MODE_KEY_LOCAL: string = 'appDarkMode';

/** 材质强度档位：本工程自有枚举（与系统 ImmersiveStyle 一一对应，便于持久化与整体调档） */
export enum MaterialTone {
  /** 极薄：几乎只剩高光，叠在封面上仍能看清底层（对应 ULTRA_THIN） */
  ULTRA_THIN = 0,
  /** 薄：强透光，适合顶部栏（对应 THIN） */
  THIN = 1,
  /** 常规：默认档，文字清晰、底层可辨（对应 REGULAR） */
  REGULAR = 2,
  /** 厚：强模糊，适合承载大量文字的浮层（对应 THICK） */
  THICK = 3,
  /** 极厚：底层几乎不可辨，接近不透明毛玻璃（对应 ULTRA_THICK） */
  ULTRA_THICK = 4,
}

/** 需要玻璃材质的界面部位（一个部位一条配置，页面按 key 取） */
export enum GlassScene {
  /** 书架顶部栏（搜索框 + 分组入口） */
  BOOKSHELF_TOP_BAR = 0,
  /** 书架底部导航（书架/发现/我的） */
  BOOKSHELF_BOTTOM_NAV = 1,
  /** 阅读界面顶部栏（退出/书名/更多） */
  READER_TOP_BAR = 2,
  /** 阅读界面底部菜单（目录/主题/字号/朗读） */
  READER_BOTTOM_MENU = 3,
  /** 目录抽屉 */
  CHAPTER_LIST_SHEET = 4,
  /** 书籍详情页头部（封面模糊渐变上的操作条） */
  BOOK_DETAIL_HEADER = 5,
  /** 搜索页搜索栏 */
  SEARCH_BAR = 6,
  /** 下拉/长按弹出菜单 */
  POPUP_MENU = 7,
  /** 朗读播放条 */
  TTS_PLAYER_BAR = 8,
  /** 设置类弹窗 */
  SETTINGS_DIALOG = 9,
  /** 底部弹出面板（换源、缓存、书源登录等） */
  BOTTOM_SHEET = 10,
  /** 轻提示条 */
  SNACK_BAR = 11,
  /** 通用应用页顶部栏（下载/备份/缓存等二级页，规范：顶部悬浮用 ULTRA_THIN） */
  APP_TOP_BAR = 12,
}

/** 材质不可用时的兜底底色语义（映射到 MD3 表面层级，避免硬编码色值） */
export enum MaterialFallbackRole {
  /** 用 scheme.surface */
  SURFACE = 0,
  /** 用 scheme.surfaceContainerLow */
  SURFACE_CONTAINER_LOW = 1,
  /** 用 scheme.surfaceContainer */
  SURFACE_CONTAINER = 2,
  /** 用 scheme.surfaceContainerHigh */
  SURFACE_CONTAINER_HIGH = 3,
  /** 用 scheme.surfaceContainerHighest */
  SURFACE_CONTAINER_HIGHEST = 4,
}

/** 单个界面部位的材质配置（纯数据） */
export class MaterialSceneConfig {
  /** 部位枚举 */
  scene: GlassScene = GlassScene.BOOKSHELF_TOP_BAR;
  /** 稳定字符串键（写进用户设置 / 备份 JSON 用，不随枚举顺序变） */
  key: string = '';
  /** 展示名（设置页「界面材质」列表用） */
  displayName: string = '';
  /** 该部位是否启用沉浸材质（用户可单独关掉） */
  enabled: boolean = true;
  /** 强度档位 */
  tone: MaterialTone = MaterialTone.REGULAR;
  /** 低算力设备（MaterialLevel.SMOOTH）降级到的档位；null 表示降级时直接关材质走兜底色 */
  lowPowerTone: MaterialTone | null = MaterialTone.THIN;
  /** 材质层着色 0xAARRGGBB；0x00000000 表示不额外叠色（纯系统材质） */
  tintColor: number = 0x00000000;
  /** 深色主题下叠加的烟熏玻璃色；0x00000000 表示深色也不叠色 */
  darkTintColor: number = 0x00000000;
  /** 反色：图标/文字需要与材质反差时置 true（系统按亮度自适应） */
  colorInvert: boolean = false;
  /** 是否让系统给材质加投影（顶部栏一般关掉，浮层打开） */
  applyShadow: boolean = true;
  /** 是否响应按压/手指的交互高光 */
  interactive: boolean = false;
  /** 材质关闭或不支持时的兜底表面层级 */
  fallback: MaterialFallbackRole = MaterialFallbackRole.SURFACE_CONTAINER;

  constructor(scene: GlassScene, key: string, displayName: string, tone: MaterialTone,
    tintColor: number, applyShadow: boolean, fallback: MaterialFallbackRole) {
    this.scene = scene;
    this.key = key;
    this.displayName = displayName;
    this.tone = tone;
    this.tintColor = tintColor;
    this.applyShadow = applyShadow;
    this.fallback = fallback;
  }
}

/** 全局材质开关（用户设置里的「界面材质」总闸） */
export class MaterialGlobalConfig {
  /** 总开关：false 时所有部位都不用材质，走 MD3 表面色 */
  enabled: boolean = true;
  /** 全局强度偏移：-1 整体减薄一档 / 0 原样 / +1 整体加厚一档 */
  intensityShift: number = 0;
  /** 深色主题是否改用烟熏玻璃（叠 darkTintColor） */
  darkGlassEnabled: boolean = true;
  /** 低算力设备是否仍尝试材质（false = 直接走兜底纯色，省电） */
  allowOnLowPower: boolean = false;

  constructor(enabled: boolean, intensityShift: number, darkGlassEnabled: boolean, allowOnLowPower: boolean) {
    this.enabled = enabled;
    this.intensityShift = intensityShift;
    this.darkGlassEnabled = darkGlassEnabled;
    this.allowOnLowPower = allowOnLowPower;
  }
}

/**
 * 沉浸材质 / 液态玻璃配置表。
 * 静态方法全部是无副作用的纯函数（除 isSupported/getDeviceLevel 读设备能力）。
 */
export class ImmersiveMaterialConfig {
  /** 全局默认配置（设置页读它做初值；改完由调用方持久化） */
  static defaults(): MaterialGlobalConfig {
    return new MaterialGlobalConfig(true, 0, true, false);
  }

  /** 设备是否支持沉浸材质 */
  static isSupported(): boolean {
    return uiMaterial.isImmersiveMaterialSupported();
  }

  /** 设备算力档位（EXQUISITE 高 / GENTLE 中 / SMOOTH 低） */
  static getDeviceLevel(): uiMaterial.MaterialLevel {
    return uiMaterial.getGlobalMaterialLevel();
  }

  /** 全部部位配置（顺序即设置页展示顺序） */
  static scenes(): MaterialSceneConfig[] {
    const list: MaterialSceneConfig[] = [];

    // 书架顶部栏：薄，无投影（紧贴状态栏），浅色主题不叠色，深色叠 35% 深底
    const topBar: MaterialSceneConfig = new MaterialSceneConfig(
      GlassScene.BOOKSHELF_TOP_BAR, 'bookshelf_top_bar', '书架顶部栏',
      // 规范：顶部悬浮组件用 ULTRA_THIN + 渐变模糊
      MaterialTone.ULTRA_THIN, 0x00000000, false, MaterialFallbackRole.SURFACE);
    topBar.darkTintColor = 0x5912110F;
    list.push(topBar);

    // 书架底部导航：常规厚度，浅色叠 32% 白以压住封面墙
    const bottomNav: MaterialSceneConfig = new MaterialSceneConfig(
      GlassScene.BOOKSHELF_BOTTOM_NAV, 'bookshelf_bottom_nav', '书架底部导航',
      // 规范：底部悬浮组件用 THIN
      MaterialTone.THIN, 0x52FFFFFF, true, MaterialFallbackRole.SURFACE_CONTAINER);
    bottomNav.darkTintColor = 0x661A110F;
    bottomNav.fallback = MaterialFallbackRole.SURFACE_CONTAINER_HIGH;
    list.push(bottomNav);

    // 阅读页顶部栏：极薄（正文优先，不许挡字） 
    const readerTop: MaterialSceneConfig = new MaterialSceneConfig(
      GlassScene.READER_TOP_BAR, 'reader_top_bar', '阅读界面顶部栏',
      MaterialTone.ULTRA_THIN, 0x00000000, false, MaterialFallbackRole.SURFACE_CONTAINER_HIGH);
    readerTop.darkTintColor = 0x4D000000;
    list.push(readerTop);

    // 阅读页底部菜单：厚（承载目录/主题/字号按钮，文字必须清晰）
    const readerMenu: MaterialSceneConfig = new MaterialSceneConfig(
      GlassScene.READER_BOTTOM_MENU, 'reader_bottom_menu', '阅读界面底部菜单',
      MaterialTone.THIN, 0x00000000, true, MaterialFallbackRole.SURFACE_CONTAINER_HIGH);
    readerMenu.darkTintColor = 0x7312110F;
    readerMenu.interactive = true;
    list.push(readerMenu);

    // 目录抽屉：极厚（长列表滚动时不透底层正文）
    const tocSheet: MaterialSceneConfig = new MaterialSceneConfig(
      GlassScene.CHAPTER_LIST_SHEET, 'chapter_list_sheet', '目录抽屉',
      MaterialTone.ULTRA_THICK, 0x00000000, true, MaterialFallbackRole.SURFACE_CONTAINER_HIGHEST);
    tocSheet.darkTintColor = 0x8012110F;
    list.push(tocSheet);

    // 详情页头部：薄（底图是模糊封面，材质只做轻微提亮）
    const detailHeader: MaterialSceneConfig = new MaterialSceneConfig(
      GlassScene.BOOK_DETAIL_HEADER, 'book_detail_header', '书籍详情头部',
      MaterialTone.ULTRA_THIN, 0x26FFFFFF, false, MaterialFallbackRole.SURFACE);
    detailHeader.darkTintColor = 0x40000000;
    list.push(detailHeader);

    // 搜索栏：常规，浅色叠 40% 白让输入框与封面墙分离
    const searchBar: MaterialSceneConfig = new MaterialSceneConfig(
      GlassScene.SEARCH_BAR, 'search_bar', '搜索栏',
      MaterialTone.ULTRA_THIN, 0x66FFFFFF, true, MaterialFallbackRole.SURFACE_CONTAINER);
    searchBar.darkTintColor = 0x5912110F;
    list.push(searchBar);

    // 弹出菜单：厚 + 投影 + 交互高光
    const popup: MaterialSceneConfig = new MaterialSceneConfig(
      GlassScene.POPUP_MENU, 'popup_menu', '弹出菜单',
      MaterialTone.THICK, 0x00000000, true, MaterialFallbackRole.SURFACE_CONTAINER_HIGH);
    popup.darkTintColor = 0x6612110F;
    popup.interactive = true;
    list.push(popup);

    // 朗读播放条：常规，交互高光
    // 朗读播放条：面积大、压在正文上，需要厚模糊才「底淡也不糊字」。
    // 原先给 THIN 是配不上 20% 白底的 —— 底淡 + 薄模糊 = 背后文字直接透上来干扰阅读。
    // 派音（lxmusic-harmony）同类的迷你播放条用到的就是最厚档，这里对齐。
    const ttsBar: MaterialSceneConfig = new MaterialSceneConfig(
      GlassScene.TTS_PLAYER_BAR, 'tts_player_bar', '朗读播放条',
      MaterialTone.ULTRA_THICK, 0x33FFFFFF, true, MaterialFallbackRole.SURFACE_CONTAINER_HIGH);
    ttsBar.darkTintColor = 0x5912110F;
    ttsBar.interactive = true;
    list.push(ttsBar);

    // 设置弹窗：极厚（表单文字多，任意底层都会干扰）
    const settings: MaterialSceneConfig = new MaterialSceneConfig(
      GlassScene.SETTINGS_DIALOG, 'settings_dialog', '设置弹窗',
      MaterialTone.ULTRA_THICK, 0x00000000, true, MaterialFallbackRole.SURFACE_CONTAINER_HIGHEST);
    settings.darkTintColor = 0x8C12110F;
    list.push(settings);

    // 底部面板：规范「半模态/大面积弹出 → ULTRA_THICK」
    const sheet: MaterialSceneConfig = new MaterialSceneConfig(
      GlassScene.BOTTOM_SHEET, 'bottom_sheet', '底部面板',
      MaterialTone.ULTRA_THICK, 0x00000000, true, MaterialFallbackRole.SURFACE_CONTAINER_HIGH);
    sheet.darkTintColor = 0x7312110F;
    list.push(sheet);

    // 通用应用页顶部栏：规范「顶部悬浮 → ULTRA_THIN + 渐变模糊」
    const appTop: MaterialSceneConfig = new MaterialSceneConfig(
      GlassScene.APP_TOP_BAR, 'app_top_bar', '应用页顶部栏',
      MaterialTone.ULTRA_THIN, 0x00000000, false, MaterialFallbackRole.SURFACE);
    appTop.darkTintColor = 0x5912110F;
    list.push(appTop);

    // 轻提示条：常规 + 投影，关掉交互高光
    const snack: MaterialSceneConfig = new MaterialSceneConfig(
      GlassScene.SNACK_BAR, 'snack_bar', '轻提示条',
      MaterialTone.REGULAR, 0x00000000, true, MaterialFallbackRole.SURFACE_CONTAINER_HIGHEST);
    snack.darkTintColor = 0x7312110F;
    snack.colorInvert = true;
    list.push(snack);

    return list;
  }

  /** 按部位取配置（未知名回退到书架顶部栏） */
  static forScene(scene: GlassScene): MaterialSceneConfig {
    const all: MaterialSceneConfig[] = ImmersiveMaterialConfig.scenes();
    for (let i = 0; i < all.length; i++) {
      if (all[i].scene === scene) {
        return all[i];
      }
    }
    return all[0];
  }

  /** 按稳定字符串键取配置（设置反序列化用） */
  static forKey(key: string): MaterialSceneConfig {
    const all: MaterialSceneConfig[] = ImmersiveMaterialConfig.scenes();
    for (let i = 0; i < all.length; i++) {
      if (all[i].key === key) {
        return all[i];
      }
    }
    return all[0];
  }

  /** 全部稳定键（写设置默认值时用） */
  static keys(): string[] {
    const all: MaterialSceneConfig[] = ImmersiveMaterialConfig.scenes();
    const out: string[] = [];
    for (let i = 0; i < all.length; i++) {
      out.push(all[i].key);
    }
    return out;
  }

  /**
   * 该部位当前是否会真的走材质：
   * 总开关开 + 部位开关开 + 设备支持 +（低算力且不允许时关掉）。
   */
  static enabled(scene: GlassScene, global?: MaterialGlobalConfig): boolean {
    const cfg: MaterialGlobalConfig = global === undefined ? ImmersiveMaterialConfig.defaults() : global;
    if (!cfg.enabled) {
      return false;
    }
    const sc: MaterialSceneConfig = ImmersiveMaterialConfig.forScene(scene);
    if (!sc.enabled) {
      return false;
    }
    if (!ImmersiveMaterialConfig.isSupported()) {
      return false;
    }
    if (ImmersiveMaterialConfig.getDeviceLevel() === uiMaterial.MaterialLevel.SMOOTH && !cfg.allowOnLowPower) {
      return false;
    }
    return true;
  }

  /** 强度档位 → 系统 ImmersiveStyle */
  static styleOf(tone: MaterialTone): uiMaterial.ImmersiveStyle {
    switch (tone) {
      case MaterialTone.ULTRA_THIN:
        return uiMaterial.ImmersiveStyle.ULTRA_THIN;
      case MaterialTone.THIN:
        return uiMaterial.ImmersiveStyle.THIN;
      case MaterialTone.THICK:
        return uiMaterial.ImmersiveStyle.THICK;
      case MaterialTone.ULTRA_THICK:
        return uiMaterial.ImmersiveStyle.ULTRA_THICK;
      default:
        return uiMaterial.ImmersiveStyle.REGULAR;
    }
  }

  /**
   * 档位中文名。
   *
   * 设置页原来直接把 `resolveTone()` 的枚举值打进文案（`档位：0`），
   * 而 0 是 ULTRA_THIN 的枚举值、不是「没生效」——用户看到 0 就以为材质坏了。
   * 一律用中文名对外表达，数字只留在日志里。
   */
  static toneLabel(tone: MaterialTone): string {
    switch (tone) {
      case MaterialTone.ULTRA_THIN:
        return '极薄';
      case MaterialTone.THIN:
        return '薄';
      case MaterialTone.THICK:
        return '厚';
      case MaterialTone.ULTRA_THICK:
        return '极厚';
      default:
        return '常规';
    }
  }

  /** 全局强度偏移的文本形式（-1 → 「-1 更薄」，0 → 「不变」，+1 → 「+1 更厚」） */
  static shiftLabel(shift: number): string {
    if (shift > 0) {
      return `+${shift} 更厚`;
    }
    if (shift < 0) {
      return `${shift} 更薄`;
    }
    return '不变';
  }

  /** 档位加减（global.intensityShift 与低算力降级共用），结果夹在 0..4 */
  static shiftTone(tone: MaterialTone, shift: number): MaterialTone {
    let v: number = tone + shift;
    if (v < MaterialTone.ULTRA_THIN) {
      v = MaterialTone.ULTRA_THIN;
    }
    if (v > MaterialTone.ULTRA_THICK) {
      v = MaterialTone.ULTRA_THICK;
    }
    return v as MaterialTone;
  }

  /**
   * 该部位最终生效的档位：
   * 高算力 → 原档 + 全局偏移；中算力 → 原档 + 全局偏移；低算力 → lowPowerTone + 偏移。
   */
  static resolveTone(scene: GlassScene, global?: MaterialGlobalConfig): MaterialTone {
    const cfg: MaterialGlobalConfig = global === undefined ? ImmersiveMaterialConfig.defaults() : global;
    const sc: MaterialSceneConfig = ImmersiveMaterialConfig.forScene(scene);
    const level: uiMaterial.MaterialLevel = ImmersiveMaterialConfig.getDeviceLevel();
    let base: MaterialTone = sc.tone;
    if (level === uiMaterial.MaterialLevel.SMOOTH) {
      if (sc.lowPowerTone !== null) {
        base = sc.lowPowerTone;
      } else {
        base = ImmersiveMaterialConfig.shiftTone(sc.tone, -1);
      }
    } else if (level === uiMaterial.MaterialLevel.GENTLE) {
      // 中等算力：极厚档太贵，压到厚
      if (base === MaterialTone.ULTRA_THICK) {
        base = MaterialTone.THICK;
      }
    }
    return ImmersiveMaterialConfig.shiftTone(base, cfg.intensityShift);
  }

  /**
   * 应用级材质状态（module.json5 里 metadata ohos.arkui.UIMaterial.state 的运行时回读）。
   * 拿不到时返回 UNKNOWN（例如系统版本没这个接口）。
   */
  static appMaterialState(): string {
    try {
      const info: uiMaterial.MaterialInfo = uiMaterial.getMaterialInfo();
      switch (info.state) {
        case uiMaterial.MaterialState.ENABLE:
          return 'ENABLE';
        case uiMaterial.MaterialState.DISABLE:
          return 'DISABLE';
        default:
          return 'DEFAULT';
      }
    } catch (e) {
      return 'UNKNOWN';
    }
  }

  /** 设备算力档位（EXQUISITE 高 / GENTLE 中 / SMOOTH 低） */
  static deviceLevelLabel(): string {
    try {
      switch (ImmersiveMaterialConfig.getDeviceLevel()) {
        case uiMaterial.MaterialLevel.EXQUISITE:
          return '高算力';
        case uiMaterial.MaterialLevel.GENTLE:
          return '中算力';
        case uiMaterial.MaterialLevel.SMOOTH:
          return '低算力';
        default:
          return '未知';
      }
    } catch (e) {
      return '未知';
    }
  }

  /**
   * 一句话说明「现在到底会不会有材质、没有的话是哪一层挡住的」。
   *
   * 之所以要这个：材质不生效有 5 个互不相干的原因（用户开关 / 部位开关 / 设备不支持 /
   * 低算力被策略关掉 / 应用级 DISABLE），之前界面只判断 isSupported()，
   * 用户看到「支持」却看不到效果，没法自查。设置页直接显示这段文字。
   */
  static diagnose(scene: GlassScene, global?: MaterialGlobalConfig): string {
    const cfg: MaterialGlobalConfig = global === undefined ? ImmersiveMaterialConfig.defaults() : global;
    const sc: MaterialSceneConfig = ImmersiveMaterialConfig.forScene(scene);
    const state: string = ImmersiveMaterialConfig.appMaterialState();
    const level: string = ImmersiveMaterialConfig.deviceLevelLabel();

    if (!cfg.enabled) {
      return `材质总开关已关闭（设备：${level}，应用级：${state}）`;
    }
    if (!sc.enabled) {
      return `「${sc.displayName}」这一处被单独关掉了`;
    }
    if (state === 'DISABLE') {
      return `应用级开关为 disable，系统会忽略所有材质设置（检查 module.json5 的 metadata）`;
    }
    let supported: boolean = false;
    try {
      supported = ImmersiveMaterialConfig.isSupported();
    } catch (e) {
      supported = false;
    }
    if (!supported) {
      return `当前设备不支持沉浸光感（设备：${level}，应用级：${state}），走纯色/模糊兜底`;
    }
    let smooth: boolean = false;
    try {
      smooth = ImmersiveMaterialConfig.getDeviceLevel() === uiMaterial.MaterialLevel.SMOOTH;
    } catch (e) {
      smooth = false;
    }
    if (smooth && !cfg.allowOnLowPower) {
      return `低算力设备且「低算力也启用」为关闭，材质整体不启用（打开它可以恢复）`;
    }
    // 生效态不再把某个部位的档位写进这句：设置页里「强度」下方已经用预览条
    // 显示了实际档位（底部导航），两处各报一个数字（顶栏薄 / 底栏常规）只会让人困惑。
    // 这里只交代「为什么生效」的三要素：算力、应用级状态、全局偏移。
    return `材质生效中（${level} · ${state} · 偏移 ${ImmersiveMaterialConfig.shiftLabel(cfg.intensityShift)}）`;
  }

  /** 该部位材质层实际着色（深色主题且开了烟熏玻璃时用 darkTintColor） */
  static tintFor(scene: GlassScene, darkTheme: boolean, global?: MaterialGlobalConfig): number {
    const cfg: MaterialGlobalConfig = global === undefined ? ImmersiveMaterialConfig.defaults() : global;
    const sc: MaterialSceneConfig = ImmersiveMaterialConfig.forScene(scene);
    if (darkTheme && cfg.darkGlassEnabled) {
      return sc.darkTintColor;
    }
    return sc.tintColor;
  }

  /**
   * 组装系统材质对象。返回 null 表示该部位此刻不该用材质，
   * 调用方改用 fallbackColor()。
   */
  static material(scene: GlassScene, darkTheme: boolean, global?: MaterialGlobalConfig): uiMaterial.ImmersiveMaterial | null {
    const cfg: MaterialGlobalConfig = global === undefined ? ImmersiveMaterialConfig.defaults() : global;
    if (!ImmersiveMaterialConfig.enabled(scene, cfg)) {
      return null;
    }
    const sc: MaterialSceneConfig = ImmersiveMaterialConfig.forScene(scene);
    const options: uiMaterial.ImmersiveOptions = {
      style: ImmersiveMaterialConfig.styleOf(ImmersiveMaterialConfig.resolveTone(scene, cfg)),
      colorInvert: sc.colorInvert,
      applyShadow: sc.applyShadow,
      interactive: sc.interactive,
    };
    const tint: number = ImmersiveMaterialConfig.tintFor(scene, darkTheme, cfg);
    if (Md3ColorScheme.alphaOf(tint) > 0) {
      options.materialColor = tint;
    }
    return new uiMaterial.ImmersiveMaterial(options);
  }

  /** 材质不可用时的兜底底色（按 fallback 角色从当前 MD3 方案取） */
  /**
   * 供 ArkUI `.systemMaterial()` 直接用：该属性签名是
   * `systemMaterial(material: SystemUiMaterial | undefined): T`，**不接受 null**。
   * 不支持材质时返回 undefined —— 组件上同时设置的 backgroundColor 作为兜底生效。
   */
  /** 读全局深色态（SettingsViewModel 的 AppStorage 键 appDarkMode，未初始化时按浅色） */
  static currentDark(): boolean {
    const v: boolean | undefined = AppStorage.get<boolean>(APP_DARK_MODE_KEY_LOCAL);
    return v === undefined ? false : v;
  }

  /**
   * 页面侧的**一行式**入口：内部已判断支持性、深色态与用户材质开关。
   * 用法：`.systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))`
   * 返回 undefined 表示走兜底 backgroundColor。
   */
  static materialFor(scene: GlassScene): uiMaterial.ImmersiveMaterial | undefined {
    // 走用户配置（AppStorage 同步读），而不是硬编码 defaults()：
    // 此前注释承诺「已判断用户材质开关」，但 material() 未传 global 时用 defaults()，
    // 导致设置页的开关形同虚设。
    return ImmersiveMaterialConfig.materialOrUndefined(scene, ImmersiveMaterialConfig.currentDark(),
      MaterialPrefs.current());
  }

  static materialOrUndefined(scene: GlassScene, darkTheme: boolean,
    global?: MaterialGlobalConfig): uiMaterial.ImmersiveMaterial | undefined {
    const m: uiMaterial.ImmersiveMaterial | null = ImmersiveMaterialConfig.material(scene, darkTheme, global);
    return m === null ? undefined : m;
  }

  static fallbackColor(scene: GlassScene, scheme: Md3ColorScheme): number {
    const sc: MaterialSceneConfig = ImmersiveMaterialConfig.forScene(scene);
    switch (sc.fallback) {
      case MaterialFallbackRole.SURFACE:
        return scheme.surface;
      case MaterialFallbackRole.SURFACE_CONTAINER_LOW:
        return scheme.surfaceContainerLow;
      case MaterialFallbackRole.SURFACE_CONTAINER:
        return scheme.surfaceContainer;
      case MaterialFallbackRole.SURFACE_CONTAINER_HIGHEST:
        return scheme.surfaceContainerHighest;
      default:
        return scheme.surfaceContainerHigh;
    }
  }
}
