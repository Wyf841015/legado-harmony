/**
 * preferences 版设置存储：让设置页的所有参数真正落盘。
 *
 * 背景：SettingsViewModel 默认用 MemorySettingsStore（进程内 Map），
 * 导致字号/行距/主题/翻页等全部「重启即回到默认」。
 *
 * 设计约束：SettingsStore 的 readString / writeString 是**同步**接口
 * （设置页首帧就要拿到值），而 preferences 的读写都是异步的，因此：
 *   · init() 在应用启动时把整份 preferences 预读进内存缓存；
 *   · readString 只读缓存（同步）；
 *   · writeString 先写缓存（立即生效），再异步 put + flush 落盘。
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { SettingsStore } from '../viewmodel/SettingsViewModel';

const PREFS_NAME: string = 'legado_app_prefs';

export class PrefsSettingsStore implements SettingsStore {
  private static cache: Map<string, string> = new Map<string, string>();
  private static prefs: preferences.Preferences | null = null;
  private static ready: boolean = false;

  /** 启动时调用一次：打开 preferences 并把已有键值读进缓存 */
  static async init(ctx: common.Context): Promise<void> {
    try {
      const options: preferences.Options = { name: PREFS_NAME };
      const p: preferences.Preferences = await preferences.getPreferences(ctx, options);
      PrefsSettingsStore.prefs = p;
      const all: Object = await p.getAll();
      // ArkTS 不允许按索引访问对象字段，逐键 getSync 读（键空间很小，成本可忽略）
      const keys: string[] = Object.keys(all);
      const map: Map<string, string> = new Map<string, string>();
      for (let i = 0; i < keys.length; i++) {
        const k: string = keys[i];
        const v: preferences.ValueType = await p.get(k, '');
        if (typeof v === 'string') {
          map.set(k, v as string);
        } else if (typeof v === 'number') {
          map.set(k, `${v as number}`);
        } else if (typeof v === 'boolean') {
          map.set(k, (v as boolean) ? '1' : '0');
        }
      }
      PrefsSettingsStore.cache = map;
      PrefsSettingsStore.ready = true;
    } catch (e) {
      PrefsSettingsStore.ready = true;
    }
  }

  static isReady(): boolean {
    return PrefsSettingsStore.ready;
  }

  /** 同步读缓存；不存在返回空串（与接口约定一致） */
  readString(key: string): string {
    const v: string | undefined = PrefsSettingsStore.cache.get(key);
    return v !== undefined ? v : '';
  }

  /**
   * 同步读布尔设置。布尔键按 AppPrefs 约定带 `.b` 后缀。
   * 供网络/解析等同步代码路径读取设置（如 SSRF 开关），不必改成 async。
   */
  static readBool(key: string, def: boolean): boolean {
    const v: string | undefined = PrefsSettingsStore.cache.get(`${key}.b`);
    if (v === undefined) {
      return def;
    }
    return v === '1' || v === 'true';
  }

  /** 同步读文本设置；空串视为未设置，回退默认值 */
  static readText(key: string, def: string): string {
    const v: string | undefined = PrefsSettingsStore.cache.get(key);
    return v !== undefined && v.length > 0 ? v : def;
  }

  /**
   * 写入后同步刷新内存缓存。
   * 设置页通过 AppPrefs 落盘，但 AppPrefs 与 PrefsSettingsStore 各持一个 preferences 句柄，
   * 若不同步缓存，运行时开关读取到的会是旧值。写入方在落盘成功后调用本方法。
   */
  static setCached(key: string, value: string): void {
    PrefsSettingsStore.cache.set(key, value);
  }

  /** 先写缓存（立即生效），再异步落盘 */
  writeString(key: string, value: string): void {
    PrefsSettingsStore.cache.set(key, value);
    const p: preferences.Preferences | null = PrefsSettingsStore.prefs;
    if (p === null) {
      return;
    }
    p.put(key, value)
      .then((): Promise<void> => {
        return p.flush();
      })
      .catch((): void => {
      });
  }
}
