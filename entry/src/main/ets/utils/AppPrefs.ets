/**
 * 轻量键值配置存储（preferences 封装）。
 *
 * 用途：存放**首页级**的小配置与统计，例如
 *   · readingGoalMinutes —— 今日阅读目标分钟数（上游 ReadingGoalCard 的 updateReadingGoal）
 *   · lastBackupAt       —— 最近一次备份成功的时间戳（首页 WebDAV 卡片副标题用）
 *
 * 为什么不用 DB：这两项是单机 UI 偏好，不属于书源/书籍等业务实体，
 * 放 preferences 更贴合上游（legado 用 SharedPreferences 存 readingGoal）。
 *
 * 为什么不用 AppStorage：AppStorage 只在进程内有效，重启即丢，
 * 而阅读目标是长期配置，必须落盘。
 *
 * 用法（页面侧先取 context）：
 *   const ctx = getContext(this) as common.UIAbilityContext;
 *   await AppPrefs.setNumber(ctx, PREF_READING_GOAL, 30);
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

/** preferences 库名 */
const PREFS_NAME: string = 'legado_app_prefs';

/** 今日阅读目标（分钟） */
export const PREF_READING_GOAL: string = 'readingGoalMinutes';
/** 最近备份成功时间（毫秒时间戳，字符串形式存储便于跨类型） */
export const PREF_LAST_BACKUP_AT: string = 'lastBackupAt';

/** 翻页动画档位（0 覆盖 / 1 滑动 / 2 视差 / 3 淡入淡出 / 4 滚动 / 5 无动画） */
export const PREF_PAGE_FLIP_MODE: string = 'readerPageFlipMode';

/**
 * 书架布局模式（0 = 网格 ShelfLayoutMode.GRID，1 = 列表 ShelfLayoutMode.LIST）。
 * 注意与上游 legado 的 bookshelfLayoutMode（0=列表，1=网格）取值相反，所以另起键名，
 * 避免和上游导入的配置混淆。
 */
export const PREF_SHELF_LAYOUT_MODE: string = 'setting.bookshelf.layoutMode.i';

/**
 * 「允许重计算书源」开关（0 关 / 1 开）。
 *
 * 关（默认）：JS 规则单次求值上限 20 万步，超了判死循环。
 * 开：放宽到 2000 万步，让「纯 JS 算签名」的书源能跑完（实测一条搜索 ~1.9s）。
 * 代价是死循环保护变弱，所以默认关、由用户显式开启。
 */
export const PREF_JS_HEAVY_SOURCES: string = 'jsHeavySources';

/** 护眼（整屏滤光）：开关 / 强度 / 跟随深色 / 时段开关 / 起止时间 */
export const PREF_EYE_ON: string = 'eyeProtectionOn';
export const PREF_EYE_INTENSITY: string = 'eyeProtectionIntensity';
export const PREF_EYE_AUTO_NIGHT: string = 'eyeProtectionAutoNight';
export const PREF_EYE_SCHEDULE: string = 'eyeProtectionSchedule';
export const PREF_EYE_START: string = 'eyeProtectionStart';
export const PREF_EYE_END: string = 'eyeProtectionEnd';

/** 朗读背景音乐池 id（'' = 不播放 BGM；取 bgm_pools.id） */
export const PREF_READ_ALOUD_BGM_POOL: string = 'readAloudBgmPoolId';
/** 朗读背景音乐音量（0..1，默认 0.25，避免盖过人声） */
export const PREF_READ_ALOUD_BGM_VOLUME: string = 'readAloudBgmVolume';
export const DEFAULT_READ_ALOUD_BGM_VOLUME: number = 0.25;
/** 朗读模式开关：1 = 多角色朗读，0 = 单引擎朗读（默认 1，未配置多角色时等同单引擎） */
export const PREF_READ_ALOUD_MULTI_ROLE: string = 'readAloudMultiRole';

/** 默认阅读目标（分钟）—— 与上游 ReadingGoalCard 默认一致 */
export const DEFAULT_READING_GOAL_MINUTES: number = 30;

export class AppPrefs {
  /** 已打开的 preferences 句柄 */
  private static prefs: preferences.Preferences | null = null;
  /** 正在打开的 Promise（并发单飞，避免重复 getPreferences） */
  private static opening: Promise<preferences.Preferences> | null = null;

  /** 取（或首次打开）preferences；并发调用共享同一个 Promise */
  private static async ensure(ctx: common.Context): Promise<preferences.Preferences> {
    if (AppPrefs.prefs !== null) {
      return AppPrefs.prefs;
    }
    if (AppPrefs.opening !== null) {
      return await AppPrefs.opening;
    }
    const options: preferences.Options = { name: PREFS_NAME };
    AppPrefs.opening = preferences.getPreferences(ctx, options);
    try {
      const p: preferences.Preferences = await AppPrefs.opening;
      AppPrefs.prefs = p;
      return p;
    } finally {
      AppPrefs.opening = null;
    }
  }

  /** 读数值；键不存在或类型不符返回 def */
  static async getNumber(ctx: common.Context, key: string, def: number): Promise<number> {
    try {
      const p: preferences.Preferences = await AppPrefs.ensure(ctx);
      const v: preferences.ValueType = await p.get(key, def);
      return typeof v === 'number' ? v as number : def;
    } catch (e) {
      return def;
    }
  }

  /** 写数值并立即 flush（避免进程被杀丢配置） */
  static async setNumber(ctx: common.Context, key: string, value: number): Promise<void> {
    const p: preferences.Preferences = await AppPrefs.ensure(ctx);
    await p.put(key, value);
    await p.flush();
  }

  /** 读字符串；缺失返回 def */
  static async getString(ctx: common.Context, key: string, def: string): Promise<string> {
    try {
      const p: preferences.Preferences = await AppPrefs.ensure(ctx);
      const v: preferences.ValueType = await p.get(key, def);
      return typeof v === 'string' ? v as string : def;
    } catch (e) {
      return def;
    }
  }

  /** 写字符串并立即 flush */
  static async setString(ctx: common.Context, key: string, value: string): Promise<void> {
    const p: preferences.Preferences = await AppPrefs.ensure(ctx);
    await p.put(key, value);
    await p.flush();
  }

  /**
   * 按前缀批量读。
   *
   * 书源 cache（`SourceCacheStore`）的键都带 `sc:` 前缀，启动时一次性捞回来，
   * 避免逐个 get 触发多次 await。
   *
   * @param prefix 键前缀；返回的 Map **已去掉前缀**
   */
  static async getByPrefix(ctx: common.Context, prefix: string): Promise<Map<string, string>> {
    const out: Map<string, string> = new Map<string, string>();
    try {
      const p: preferences.Preferences = await AppPrefs.ensure(ctx);
      const all: ESObject = await p.getAll();
      if (all === null || all === undefined) {
        return out;
      }
      const rec: Record<string, ESObject> = all as Record<string, ESObject>;
      const keys: string[] = Object.keys(rec);
      for (let i: number = 0; i < keys.length; i++) {
        const k: string = keys[i];
        if (k.indexOf(prefix) !== 0) {
          continue;
        }
        const v: ESObject = rec[k];
        if (typeof v === 'string') {
          out.set(k.substring(prefix.length), v as string);
        }
      }
    } catch (e) {
      // 读失败当没有（不能让配置读取拖垮主流程）
    }
    return out;
  }

  /**
   * 批量写 + **一次** flush。
   *
   * 逐条 `setString` 每条都 flush，书源脚本一次会话可能写几十次，
   * 每次都落盘会明显拖慢正文解析。
   */
  static async setBatch(ctx: common.Context, entries: Map<string, string>): Promise<void> {
    if (entries.size === 0) {
      return;
    }
    const p: preferences.Preferences = await AppPrefs.ensure(ctx);
    const keys: string[] = [];
    entries.forEach((value: string, key: string): void => {
      keys.push(key);
    });
    // 逐条容错，分批并行。
    //
    // 原来是一整串 Promise.all：任何一条 put 失败（典型是某条大 value 触平台
    // 单值上限）会让**整批**回滚 —— 同批里健康的键也一起没落盘，表现出来
    // 是书源缓存莫名丢失、下次进源重新初始化。这里改成每 BATCH_SIZE 条一组，
    // 失败只丢那一条，并记下首次错误供上层判断。
    const BATCH_SIZE: number = 8;
    let failed: number = 0;
    let firstError: ESObject | null = null;
    for (let i = 0; i < keys.length; i += BATCH_SIZE) {
      const chunk: Promise<void>[] = [];
      const end: number = Math.min(i + BATCH_SIZE, keys.length);
      for (let j = i; j < end; j++) {
        const key: string = keys[j];
        const value: string | undefined = entries.get(key);
        if (value === undefined) {
          continue;
        }
        chunk.push(p.put(key, value).catch((raw: ESObject): void => {
          failed++;
          if (firstError === null) {
            firstError = raw;
          }
        }));
      }
      await Promise.all(chunk);
    }
    await p.flush();
    // 全失败才抛给上层重试；部分失败记日志继续（别让一条坏数据卡死整批）
    // 注：ArkTS 的 throw 只接受 Error 及子类（arkts-limited-throw），不能直接抛原始对象
    if (failed > 0 && failed === keys.length && firstError !== null) {
      throw new Error(`setBatch 全部失败(${failed}): ${firstError}`);
    }
    if (failed > 0) {
      console.warn(`[AppPrefs] setBatch 部分失败 ${failed}/${keys.length}`);
    }
  }

  /** 批量删（值传空串等价于删除语义，但键会残留；这里显式 delete） */
  static async removeKeys(ctx: common.Context, keys: string[]): Promise<void> {
    if (keys.length === 0) {
      return;
    }
    try {
      const p: preferences.Preferences = await AppPrefs.ensure(ctx);
      const pending: Promise<void>[] = [];
      for (let i: number = 0; i < keys.length; i++) {
        pending.push(p.delete(keys[i]));
      }
      await Promise.all(pending);
      await p.flush();
    } catch (e) {
      // 同上
    }
  }
}
