/**
 * 崩溃记录落盘（对应上游 help/CrashHandler.kt）。
 *
 * 上游用 Thread.UncaughtExceptionHandler 捕获并写文件；鸿蒙的对应物是
 * `errorManager.on('error', observer)` —— 官方文档明确写着：注册后能捕获应用内的
 * JS 崩溃，"捕获到异常后应用不会自动退出，建议在回调里自行同步退出"。
 *
 * 落盘位置：沙箱 `filesDir/crashes/`（不是 cacheDir —— 崩溃记录可能要被用户翻出来贴 issue，
 * 放 cache 会被系统随时清掉）。
 *
 * 只写本机，**没有任何后台上报**。设置里的「禁用崩溃上报」开关关掉后连本机记录也不写。
 */
import { errorManager } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { FileUtils } from '../utils/FileUtils';
import { AppPrefs } from '../utils/AppPrefs';
import {
  CrashContext, CrashRecord, CRASH_FILE_EXT, CRASH_MAX_FILES, buildCrashText, buildRecordList,
  filesToTrim, reasonOf, uniqueCrashFileName, formatSize
} from '../core/CrashLog';

/** 崩溃记录目录名（在 filesDir 下） */
export const CRASH_DIR_NAME: string = 'crashes';

/**
 * 设置项 key（「禁用崩溃上报」开关）。
 *
 * 注意这个开关的原始文案有误导性：本应用**从来没有**崩溃上报，
 * 崩溃记录只写本机。所以它实际控制的是「要不要留本机记录」。
 */
export const SETTING_KEY_DISABLE_CRASH_REPORT: string = 'setting.private.disableCrashReport';

/** 日志前缀 */
const TAG: string = '[CrashRecorder]';

/** 是否启用本机崩溃记录（由设置项控制，默认开） */
let enabled: boolean = true;

/** 已注册的 observer id（重复 init 时不重复注册） */
let observerId: number = -1;

/** 当前场景（页面可更新，崩溃时写进记录） */
let currentScene: string = '';

/** 提供给记录的设备/版本信息 */
let crashContext: CrashContext = new CrashContext();

/** 崩溃记录目录绝对路径；沙箱未注入时返回空串 */
export function crashDir(): string {
  const root: string = FileUtils.filesDir();
  if (root.length === 0) {
    return '';
  }
  return FileUtils.getPath(root, [CRASH_DIR_NAME]);
}

/**
 * 从持久化设置里读开关，更新内存标志。
 * EntryAbility 启动时调一次；设置页切换时由 SettingsListShell 直接调上面的 setter。
 */
export async function loadSettingIntoFlag(ctx: common.Context): Promise<boolean> {
  try {
    const n: number = await AppPrefs.getNumber(ctx, `${SETTING_KEY_DISABLE_CRASH_REPORT}.b`, 0);
    enabled = n === 0;
  } catch (raw) {
    // 读失败保持默认（开启记录）
    enabled = true;
  }
  return enabled;
}

/** 设置开关（对应设置里的「禁用崩溃上报」） */
export function setCrashRecordingEnabled(value: boolean): void {
  enabled = value;
}

export function isCrashRecordingEnabled(): boolean {
  return enabled;
}

/** 页面切换时更新场景（写进崩溃记录，便于定位） */
export function setCrashScene(scene: string): void {
  currentScene = scene === null || scene === undefined ? '' : scene;
}

/** 注入版本/设备信息（EntryAbility 启动时调一次） */
export function setCrashContext(ctx: CrashContext): void {
  crashContext = ctx;
}

/**
 * 注册崩溃捕获。**必须在 EntryAbility.onCreate 里调**（主线程）。
 *
 * 注意：注册后崩溃不会自动退出应用，回调里只做落盘 —— 不做自动重启/退出，
 * 因为鸿蒙下强退给用户的观感更差（白屏重进），而且崩溃现场还留着可复现。
 */
export function installCrashHandler(): boolean {
  if (observerId >= 0) {
    return true;
  }
  try {
    const observer: errorManager.ErrorObserver = {
      onUnhandledException: (errMsg: string): void => {
        // errMsg 里已含 message + stack
        recordCrash(errMsg === undefined || errMsg === null ? '未知崩溃' : errMsg, '');
      },
      onException: (errObject: Error): void => {
        const msg: string = errObject.message === undefined ? `${errObject}` : errObject.message;
        const stack: string = errObject.stack === undefined ? '' : errObject.stack;
        recordCrash(msg, stack);
      }
    };
    observerId = errorManager.on('error', observer);
    console.info(`${TAG} 崩溃捕获已注册，id=${observerId}`);
    return true;
  } catch (raw) {
    const err = raw as BusinessError;
    console.error(`${TAG} 注册崩溃捕获失败: ${err.code} ${err.message}`);
    return false;
  }
}

/** 卸载（一般不需要；调试用） */
export function uninstallCrashHandler(): void {
  if (observerId < 0) {
    return;
  }
  try {
    errorManager.off('error', observerId);
  } catch (raw) {
    console.warn(`${TAG} 卸载失败: ${raw}`);
  }
  observerId = -1;
}

/**
 * 写一条崩溃记录。
 *
 * 失败时**只打日志不抛**：崩溃处理路径里再抛异常会把现场彻底弄丢。
 */
export async function recordCrash(reason: string, stack: string): Promise<string> {
  if (!enabled) {
    return '';
  }
  const dir: string = crashDir();
  if (dir.length === 0) {
    console.warn(`${TAG} 沙箱目录未注入，崩溃记录丢弃`);
    return '';
  }
  try {
    const now: number = Date.now();
    const existing: string[] = await listFileNames(dir);
    const fileName: string = uniqueCrashFileName(now, existing);
    const ctx: CrashContext = new CrashContext(crashContext.versionName, crashContext.deviceModel,
      crashContext.osVersion, currentScene.length > 0 ? currentScene : crashContext.scene);
    const text: string = buildCrashText(reason, stack, ctx, now);
    const path: string = FileUtils.getPath(dir, [fileName]);
    const okWrite: boolean = await FileUtils.writeText(path, text, 'utf-8');
    if (!okWrite) {
      console.error(`${TAG} 写崩溃记录失败: ${path}`);
      return '';
    }
    // 超出保留上限删最老的
    const records: CrashRecord[] = await listRecords();
    const trim: string[] = filesToTrim(records, CRASH_MAX_FILES);
    for (let i = 0; i < trim.length; i++) {
      await removeCrash(trim[i]);
    }
    return fileName;
  } catch (raw) {
    console.error(`${TAG} 崩溃记录异常: ${raw}`);
    return '';
  }
}

/** 列出所有崩溃记录（新的在前） */
export async function listRecords(): Promise<CrashRecord[]> {
  const dir: string = crashDir();
  if (dir.length === 0) {
    return [];
  }
  const names: string[] = await listFileNames(dir);
  const sizes: Map<string, number> = new Map<string, number>();
  for (let i = 0; i < names.length; i++) {
    sizes.set(names[i], 0);
  }
  const records: CrashRecord[] = buildRecordList(names, (name: string): number => {
    const v: number | undefined = sizes.get(name);
    return v === undefined ? 0 : v;
  });
  // 补上大小与摘要（要读文件，放循环里逐个读）
  for (let i = 0; i < records.length; i++) {
    const path: string = FileUtils.getPath(dir, [records[i].fileName]);
    try {
      const text: string = await FileUtils.readText(path, 'utf-8');
      records[i].bytes = text.length;
      records[i].reason = reasonOf(text);
    } catch (raw) {
      // 读失败不影响列出
      records[i].reason = '';
    }
  }
  return records;
}

/** 读一条记录的全文 */
export async function readCrash(fileName: string): Promise<string> {
  const dir: string = crashDir();
  if (dir.length === 0 || fileName.length === 0) {
    return '';
  }
  try {
    return await FileUtils.readText(FileUtils.getPath(dir, [fileName]), 'utf-8');
  } catch (raw) {
    console.warn(`${TAG} 读崩溃记录失败: ${fileName}`);
    return '';
  }
}

/** 删一条 */
export async function removeCrash(fileName: string): Promise<boolean> {
  const dir: string = crashDir();
  if (dir.length === 0 || fileName.length === 0) {
    return false;
  }
  try {
    // FileUtils 区分 unlink/rmdir，用 deletePath(不是目录) 走 unlink
    await FileUtils.deletePath(FileUtils.getPath(dir, [fileName]), false);
    return true;
  } catch (raw) {
    console.warn(`${TAG} 删崩溃记录失败: ${fileName}`);
    return false;
  }
}

/** 清空全部 */
export async function clearAll(): Promise<number> {
  const records: CrashRecord[] = await listRecords();
  let done: number = 0;
  for (let i = 0; i < records.length; i++) {
    if (await removeCrash(records[i].fileName)) {
      done += 1;
    }
  }
  return done;
}

/** 统计（条数 + 总大小文案） */
export async function summary(): Promise<string> {
  const records: CrashRecord[] = await listRecords();
  if (records.length === 0) {
    return '没有崩溃记录';
  }
  let bytes: number = 0;
  for (let i = 0; i < records.length; i++) {
    bytes += records[i].bytes;
  }
  return `${records.length} 条记录 · ${formatSize(bytes)}`;
}

/** 目录内文件名列表；目录不存在时返回空 */
async function listFileNames(dir: string): Promise<string[]> {
  try {
    if (!(await FileUtils.exist(dir))) {
      return [];
    }
    const paths: string[] = await FileUtils.listFiles(dir, null, 0);
    const names: string[] = [];
    for (let i = 0; i < paths.length; i++) {
      names.push(FileUtils.getName(paths[i]));
    }
    return names;
  } catch (raw) {
    console.warn(`${TAG} 列目录失败: ${raw}`);
    return [];
  }
}
