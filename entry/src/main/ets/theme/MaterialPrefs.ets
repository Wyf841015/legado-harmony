/*
 * 沉浸材质用户配置的持久化与全局读取。
 *
 * 背景：ImmersiveMaterialConfig.materialFor() 的注释写着「内部已判断支持性、
 * 深色态与用户材质开关」，但 material() 在未传 global 时用的是硬编码
 * defaults() —— 用户开关实际从未被读过。本文件补上这条链路：
 *
 *   Preferences（落盘） → AppStorage（同步读，页面渲染期不能异步）
 *                       → ImmersiveMaterialConfig.materialFor()
 *
 * 之所以走 AppStorage 而不是每次 await Preferences：materialFor 在每个页面的
 * build() 里同步调用，异步读会让首帧材质闪断。
 */
import { preferences } from '@kit.ArkData';
import { MaterialGlobalConfig, ImmersiveMaterialConfig } from './ImmersiveMaterialConfig';

/** AppStorage 键 */
export const MATERIAL_CONFIG_KEY: string = 'materialGlobalConfig';
/** Preferences 文件名 */
const PREF_STORE: string = 'material_prefs';
const PREF_ENABLED: string = 'enabled';
const PREF_INTENSITY: string = 'intensityShift';
const PREF_DARK_GLASS: string = 'darkGlassEnabled';
const PREF_LOW_POWER: string = 'allowOnLowPower';

export class MaterialPrefs {

  /** 内存中唯一的配置对象（AppStorage 里存的就是它） */
  private static cached: MaterialGlobalConfig | null = null;

  /**
   * 取当前配置（同步）。未初始化时返回 defaults()。
   * 页面 build() 里可以直接调用。
   */
  static current(): MaterialGlobalConfig {
    if (MaterialPrefs.cached !== null) {
      return MaterialPrefs.cached;
    }
    const stored: MaterialGlobalConfig | undefined =
      AppStorage.get<MaterialGlobalConfig>(MATERIAL_CONFIG_KEY);
    if (stored !== undefined) {
      MaterialPrefs.cached = stored;
      return stored;
    }
    const fallback: MaterialGlobalConfig = ImmersiveMaterialConfig.defaults();
    MaterialPrefs.cached = fallback;
    AppStorage.setOrCreate<MaterialGlobalConfig>(MATERIAL_CONFIG_KEY, fallback);
    return fallback;
  }

  /**
   * 启动或进入设置页时从 Preferences 恢复。
   * 失败不抛（材质是装饰性能力，不该因此让应用起不来）。
   */
  static async load(context: Context): Promise<MaterialGlobalConfig> {
    const fallback: MaterialGlobalConfig = ImmersiveMaterialConfig.defaults();
    try {
      const store: preferences.Preferences = await preferences.getPreferences(context, PREF_STORE);
      const cfg: MaterialGlobalConfig = new MaterialGlobalConfig(
        await store.get(PREF_ENABLED, fallback.enabled) as boolean,
        await store.get(PREF_INTENSITY, fallback.intensityShift) as number,
        await store.get(PREF_DARK_GLASS, fallback.darkGlassEnabled) as boolean,
        await store.get(PREF_LOW_POWER, fallback.allowOnLowPower) as boolean
      );
      MaterialPrefs.apply(cfg);
      return cfg;
    } catch (raw) {
      console.error('[MaterialPrefs] 读取失败，用默认值: ' + `${raw}`);
      MaterialPrefs.apply(fallback);
      return fallback;
    }
  }

  /** 落盘并同步 AppStorage */
  static async save(context: Context, cfg: MaterialGlobalConfig): Promise<void> {
    MaterialPrefs.apply(cfg);
    const store: preferences.Preferences = await preferences.getPreferences(context, PREF_STORE);
    await store.put(PREF_ENABLED, cfg.enabled);
    await store.put(PREF_INTENSITY, cfg.intensityShift);
    await store.put(PREF_DARK_GLASS, cfg.darkGlassEnabled);
    await store.put(PREF_LOW_POWER, cfg.allowOnLowPower);
    await store.flush();
  }

  /** 只更新内存与 AppStorage（拖动滑杆时避免每帧落盘） */
  static apply(cfg: MaterialGlobalConfig): void {
    MaterialPrefs.cached = cfg;
    AppStorage.setOrCreate<MaterialGlobalConfig>(MATERIAL_CONFIG_KEY, cfg);
  }
}
