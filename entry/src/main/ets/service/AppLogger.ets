/**
 * 应用日志落盘（对应实验室设置 `lab.verboseLog`）。
 *
 * 上游 legado 有 XLog/日志文件；本工程此前只有 hilog（系统日志，重启即丢）和崩溃记录。
 * 本模块提供分级日志：开发排查时把 debug/info/warn/error 追加写入沙箱
 * `filesDir/logs/app.log`，单文件超过 MAX_BYTES 时轮转为 app.1.log（最多 KEEP 份），
 * 用户可在「文件管理」里看到并清理。
 *
 * 开关默认关闭：关闭时只打 hilog（零落盘成本）；打开时才写文件。
 * 通过 SettingsBridge.on 订阅 `lab.verboseLog.b`，实现即时生效。
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FileUtils } from '../utils/FileUtils';
import { SettingsBridge, KEY_VERBOSE_LOG } from '../utils/SettingsBridge';

const DOMAIN: number = 0x0e01;
const TAG: string = 'LegadoLog';
/** 日志目录名（filesDir 下） */
export const LOG_DIR_NAME: string = 'logs';
/** 当前日志文件名 */
const LOG_FILE: string = 'app.log';
/** 单文件上限（512KB），超过即轮转 */
const MAX_BYTES: number = 512 * 1024;
/** 保留的历史份数 */
const KEEP_FILES: number = 3;
/** 写入节流：两次落盘之间的最小间隔（毫秒），避免高频日志拖慢 UI */
const FLUSH_THROTTLE_MS: number = 800;

/** 是否写文件（由设置控制） */
let fileEnabled: boolean = false;
/** 待写入缓冲 */
let pending: string = '';
/** 上次落盘时间 */
let lastFlush: number = 0;
/** 是否已注册监听 */
let subscribed: boolean = false;

/** 日志目录绝对路径 */
export function logDir(): string {
  const root: string = FileUtils.filesDir();
  if (root.length === 0) {
    return '';
  }
  return FileUtils.getPath(root, [LOG_DIR_NAME]);
}

function currentLogPath(): string {
  const dir: string = logDir();
  return dir.length > 0 ? FileUtils.getPath(dir, [LOG_FILE]) : '';
}

/** 启动时调用：读设置 + 订阅变更 */
export async function initAppLogger(): Promise<void> {
  fileEnabled = SettingsBridge.bool(KEY_VERBOSE_LOG, false);
  if (!subscribed) {
    SettingsBridge.on(`${KEY_VERBOSE_LOG}.b`, (_key: string, value: string): void => {
      fileEnabled = value === '1' || value === 'true';
      if (fileEnabled) {
        void appendLine(`[${nowText()}] 详细日志已开启`);
      }
    });
    subscribed = true;
  }
}

export function isVerboseLogEnabled(): boolean {
  return fileEnabled;
}

function nowText(): string {
  const d: Date = new Date();
  const p: (n: number) => string = (n: number): string => (n < 10 ? `0${n}` : `${n}`);
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ` +
    `${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
}

function levelText(level: string): string {
  return level === 'V' ? 'DEBUG' : level;
}

/** 记一条日志。level: V/D/I/W/E */
export function log(level: string, tag: string, message: string): void {
  const line: string = `[${levelText(level)}] [${tag}] ${message}`;
  switch (level) {
    case 'E':
      hilog.error(DOMAIN, TAG, '%{public}s', line);
      break;
    case 'W':
      hilog.warn(DOMAIN, TAG, '%{public}s', line);
      break;
    case 'I':
      hilog.info(DOMAIN, TAG, '%{public}s', line);
      break;
    default:
      hilog.debug(DOMAIN, TAG, '%{public}s', line);
      break;
  }
  if (fileEnabled) {
    void appendLine(`[${nowText()}] ${line}`);
  }
}

export function v(tag: string, message: string): void { log('V', tag, message); }
export function d(tag: string, message: string): void { log('D', tag, message); }
export function i(tag: string, message: string): void { log('I', tag, message); }
export function w(tag: string, message: string): void { log('W', tag, message); }
export function e(tag: string, message: string): void { log('E', tag, message); }

/** 追加一行到缓冲，必要时节流落盘 */
async function appendLine(text: string): Promise<void> {
  pending += text + '\n';
  const now: number = Date.now();
  if (now - lastFlush < FLUSH_THROTTLE_MS) {
    return;
  }
  await flush();
}

/** 强制落盘（页面退出/关键时刻调用） */
export async function flush(): Promise<void> {
  lastFlush = Date.now();
  if (pending.length === 0) {
    return;
  }
  const text: string = pending;
  pending = '';
  const dir: string = logDir();
  if (dir.length === 0) {
    return;
  }
  try {
    await FileUtils.makeDirs(dir);
    const path: string = currentLogPath();
    if (await FileUtils.exist(path)) {
      const size: number = await FileUtils.getLength(path);
      if (size + text.length > MAX_BYTES) {
        await rotate(path);
      }
    }
    await FileUtils.appendText(path, text);
  } catch (err) {
    // 日志写入失败绝不能影响业务（它只在开关打开时启用）
    hilog.warn(DOMAIN, TAG, 'append log failed: %{public}s', `${err}`);
  }
}

/** 轮转：app.log -> app.1.log -> app.2.log -> app.3.log（丢弃最旧） */
async function rotate(path: string): Promise<void> {
  const dir: string = logDir();
  const oldest: string = FileUtils.getPath(dir, [`app.${KEEP_FILES}.log`]);
  if (await FileUtils.exist(oldest)) {
    await FileUtils.deletePath(oldest, false);
  }
  for (let i = KEEP_FILES - 1; i >= 1; i--) {
    const from: string = FileUtils.getPath(dir, [`app.${i}.log`]);
    if (await FileUtils.exist(from)) {
      await FileUtils.rename(from, FileUtils.getPath(dir, [`app.${i + 1}.log`]));
    }
  }
  await FileUtils.rename(path, FileUtils.getPath(dir, ['app.1.log']));
}
