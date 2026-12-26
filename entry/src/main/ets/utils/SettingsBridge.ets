/**
 * 设置桥接：把「设置页写入」广播给运行时消费方，实现开关即时生效。
 *
 * 背景：本工程设置值落盘走 AppPrefs（preferences），读取走 PrefsSettingsStore 的内存缓存。
 * 之前只有「崩溃记录」一个开关做了即时生效的硬编码分支（SettingsListShell.setBool 里 if key===...）。
 * 随着 26 项待办接入消费方，逐项加 if 会不可维护，因此抽一个极简的发布/订阅中心：
 *   · SettingsListShell 写值后调用 SettingsBridge.notify(key, value)；
 *   · 消费方在启动时用 SettingsBridge.on(key, cb) 注册回调，或直接用 PrefsSettingsStore.readBool 同步读。
 *
 * 不引入 emitter：纯进程内回调， ArkTS 兼容性最好，也不会因事件丢失导致设置不生效。
 */
import { PrefsSettingsStore } from './PrefsSettingsStore';

type SettingChangeListener = (key: string, value: string) => void;

export class SettingsBridge {
  private static listeners: Map<string, SettingChangeListener[]> = new Map<string, SettingChangeListener[]>();
  /** 全局监听（任意键变化都收到，适合"重读全部设置"的消费方） */
  private static anyListeners: SettingChangeListener[] = [];

  /** 注册某个键的监听；重复注册同一函数引用会被去重 */
  static on(key: string, listener: SettingChangeListener): void {
    const arr: SettingChangeListener[] | undefined = SettingsBridge.listeners.get(key);
    if (arr === undefined) {
      SettingsBridge.listeners.set(key, [listener]);
      return;
    }
    for (let i = 0; i < arr.length; i++) {
      if (arr[i] === listener) {
        return;
      }
    }
    arr.push(listener);
  }

  /** 注册全局监听 */
  static onAny(listener: SettingChangeListener): void {
    SettingsBridge.anyListeners.push(listener);
  }

  /** 通知键值变化。SettingsListShell 在缓存与落盘更新后调用。 */
  static notify(key: string, value: string): void {
    // 先刷新同步读缓存，保证回调里 readBool/readText 拿到新值
    PrefsSettingsStore.setCached(key, value);
    const arr: SettingChangeListener[] | undefined = SettingsBridge.listeners.get(key);
    if (arr !== undefined) {
      for (let i = 0; i < arr.length; i++) {
        try {
          arr[i](key, value);
        } catch (e) {
          console.warn(`[SettingsBridge] listener failed for ${key}: ${e}`);
        }
      }
    }
    for (let i = 0; i < SettingsBridge.anyListeners.length; i++) {
      try {
        SettingsBridge.anyListeners[i](key, value);
      } catch (e) {
        console.warn(`[SettingsBridge] any listener failed for ${key}: ${e}`);
      }
    }
  }

  /** 同步读布尔（布尔键带 .b 后缀，由调用方传入基础键） */
  static bool(key: string, def: boolean): boolean {
    return PrefsSettingsStore.readBool(key, def);
  }

  /** 同步读文本 */
  static text(key: string, def: string): string {
    return PrefsSettingsStore.readText(key, def);
  }
}

/* ────────────────────────── 设置键常量（与 SettingsPageDefs 一一对应）────────────────────────── */

export const KEY_CACHE_DIR_NAME: string = 'setting.other.cacheDirName';
export const KEY_ENABLE_JS_ENGINE: string = 'setting.lab.enableJsEngine';
export const KEY_STRICT_RULE_CHECK: string = 'setting.lab.strictRuleCheck';
export const KEY_XPATH_CACHE: string = 'setting.lab.xpathCache';
export const KEY_PARALLEL_PARSE: string = 'setting.lab.parallelParse';
export const KEY_VERBOSE_LOG: string = 'setting.lab.verboseLog';
export const KEY_SHOW_PERF_OVERLAY: string = 'setting.lab.showPerfOverlay';
export const KEY_TRANSLATE_ENDPOINT: string = 'setting.translate.endpoint';
export const KEY_TRANSLATE_API_KEY: string = 'setting.translate.apiKey';
export const KEY_TRANSLATE_TARGET_LANG: string = 'setting.translate.targetLang';
export const KEY_TRANSLATE_AUTO: string = 'setting.translate.autoTranslate';
export const KEY_TRANSLATE_KEEP_ORIGINAL: string = 'setting.translate.keepOriginal';
export const KEY_TRANSLATE_MERGE_PARAGRAPH: string = 'setting.translate.mergeParagraph';
export const KEY_MANGA_RIGHT_TO_LEFT: string = 'setting.manga.rightToLeft';
export const KEY_MANGA_CROP_BORDERS: string = 'setting.manga.cropBorders';
export const KEY_MANGA_DOUBLE_PAGE: string = 'setting.manga.doublePageLandscape';
export const KEY_HIDE_RECENT: string = 'setting.private.hideRecent';
export const KEY_BLOCK_PRIVATE_NET: string = 'setting.private.blockPrivateNet';
export const KEY_STRIP_REFERER: string = 'setting.private.stripReferer';
export const KEY_BUBBLE_PACKAGE: string = 'setting.bubble.package';
export const KEY_BUBBLE_FORCE_SOFTWARE: string = 'setting.bubble.forceSoftware';
export const KEY_COVER_AUTO_FILL_DOUBAN: string = 'setting.cover.autoFillDouban';
/** 元数据严格匹配开关：true=书名+作者双字段严格校验，false（默认）=模糊匹配 */
export const KEY_COVER_STRICT_MATCH: string = 'setting.cover.strictMatch';
export const KEY_COVER_CACHE_REMOTE: string = 'setting.cover.cacheRemote';
export const KEY_COVER_QUALITY: string = 'setting.cover.quality';
export const KEY_DOWNLOAD_THREADS: string = 'setting.download.threadCount';
export const KEY_DOWNLOAD_RETRY: string = 'setting.download.retry';
export const KEY_DOWNLOAD_WIFI_ONLY: string = 'setting.download.wifiOnly';
/** 阅读尺开关（落盘键 reader.ruler.b，阅读页设置面板与全局阅读设置共用） */
export const KEY_READER_RULER: string = 'reader.ruler';
/** 单手模式开关（落盘键 reader.oneHand.b，入口在阅读页「更多」第一项） */
export const KEY_READER_ONE_HAND: string = 'reader.oneHand';
/** 连续阅读休息提醒开关（落盘键 reader.restReminder.enabled.b） */
export const KEY_REST_REMINDER_ENABLED: string = 'reader.restReminder.enabled';
/** 连续阅读休息提醒间隔（分钟，文本键 reader.restReminder.minutes） */
export const KEY_REST_REMINDER_MINUTES: string = 'reader.restReminder.minutes';
