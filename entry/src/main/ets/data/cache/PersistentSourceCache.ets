/**
 * SourceCacheStore 的持久化实现。
 *
 * 背景：core/BaseSource.ets 里书源的登录头、cookie、userInfo、sourceVariable
 * 以及自定义变量共 13 处都读写 gCache，但 setSourceCache() 全仓从未被调用过 ——
 * gCache 永远是 MemorySourceCache，进程一退这些数据全丢。用户能直接感知到的
 * 后果是：书源登录过、重启 App 又要重新登录。
 *
 * 为什么 get/delete 走内存而不是直接查 preferences：
 *   SourceCacheStore 的契约是同步的（BaseSource 里 getLoginHeader() 之类都是同步
 *   返回 string），而 preferences 只有异步 API。所以启动时把已有键值全量预加载进
 *   内存 Map，读走内存；写时先改内存再异步落盘。
 *
 * 已知竞态：注入是异步的，若在 create() 完成前就有代码读缓存，会读到空值。
 * 实际链路里书源是在页面 onAppear 之后才加载，远晚于 EntryAbility.onCreate，
 * 所以正常启动不会撞上；但进程被系统秒起秒杀这类极端情况下，第一次读可能读到空。
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { SourceCacheStore } from '../../core/BaseSource';

/** 与 AppPrefs 的 prefs 文件分开存：书源缓存条目多且随时写，不该和设置项互相拖累 */
const SOURCE_CACHE_PREFS_NAME: string = 'source_cache';

export class PersistentSourceCache implements SourceCacheStore {
  private store: Map<string, string> = new Map<string, string>();
  private prefs: preferences.Preferences | null = null;

  /**
   * 打开 preferences 并把已有条目全量灌进内存。
   *
   * 预加载失败不抛：宁可退化成「等同于原来的纯内存缓存」，也不能因为读缓存
   * 出错就让整个 App 起不来。
   */
  static async create(ctx: common.Context): Promise<PersistentSourceCache> {
    const out: PersistentSourceCache = new PersistentSourceCache();
    const options: preferences.Options = { name: SOURCE_CACHE_PREFS_NAME };
    const p: preferences.Preferences = await preferences.getPreferences(ctx, options);
    out.prefs = p;
    try {
      const all: Object = await p.getAll();
      const rec: Record<string, preferences.ValueType> = all as Record<string, preferences.ValueType>;
      const keys: string[] = Object.keys(rec);
      for (let i = 0; i < keys.length; i++) {
        const v: preferences.ValueType = rec[keys[i]];
        if (typeof v === 'string') {
          out.store.set(keys[i], v as string);
        }
      }
    } catch (raw) {
      console.warn('[PersistentSourceCache] 预加载失败，退化为内存缓存: ' + `${raw}`);
    }
    return out;
  }

  get(key: string): string {
    const v: string | undefined = this.store.get(key);
    return v === undefined ? '' : v;
  }

  put(key: string, value: string): void {
    this.store.set(key, value);
    const p: preferences.Preferences | null = this.prefs;
    if (p === null) {
      return;
    }
    // 落盘是尽力而为：写失败不影响内存态，用户本次使用仍正常
    p.put(key, value).then((): void => {
      p.flush().catch((): void => {
      });
    }).catch((raw: Object): void => {
      console.warn('[PersistentSourceCache] 写入失败 key=' + key + ': ' + `${raw}`);
    });
  }

  delete(key: string): void {
    this.store.delete(key);
    const p: preferences.Preferences | null = this.prefs;
    if (p === null) {
      return;
    }
    p.delete(key).then((): void => {
      p.flush().catch((): void => {
      });
    }).catch((): void => {
    });
  }

  /** 当前内存条目数（诊断用，也便于测试断言预加载生效） */
  size(): number {
    return this.store.size;
  }
}
