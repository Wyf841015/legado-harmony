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
}
