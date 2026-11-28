/**
 * 崩溃记录（上游 help/CrashHandler.kt + ui/about/CrashReportScreen.kt）。
 *
 * 上游做法：Thread.UncaughtExceptionHandler 捕获 → 写 `yyyy-MM-dd-HH-mm-ss` 命名的文件 →
 * 启动 CrashReportActivity 显示全文。鸿蒙这边的对应物是
 * `errorManager.on('error')`（JS 未捕获异常）+ 沙箱 filesDir 落盘。
 *
 * 本文件只放**纯逻辑**（可 Node 断言）：记录文本拼装、文件名解析、列表排序与摘要、
 * 保留策略。真正碰 errorManager / 文件系统的在 service/CrashRecorder.ets。
 *
 * 三条设计取舍：
 *   ① 崩溃记录**只写本机**，不做任何后台上报。设置里那个"禁用崩溃上报"开关
 *      本来就该是这个意思（关掉后连本机记录也不写）。
 *   ② 文件名用 `yyyy-MM-dd-HH-mm-ss`（与上游同格式），既能排序又能一眼看出时间；
 *      同一秒内多次崩溃加 `-2` `-3` 后缀，不覆盖前一条。
 *   ③ 只保留最近 N 条（默认 20）：崩溃日志可能带整段堆栈，无限积累会吃掉沙箱空间。
 */

/** 一条崩溃记录（列表项） */
export class CrashRecord {
  /** 文件名（含扩展名） */
  fileName: string = '';
  /** 从文件名解析出的时间戳（ms）；解析失败为 0 */
  timeMs: number = 0;
  /** 字节大小 */
  bytes: number = 0;
  /** 摘要：记录里第一行"原因"（列表上显示） */
  reason: string = '';

  constructor(fileName: string = '') {
    this.fileName = fileName;
  }

  /** 显示用时间：yyyy-MM-dd HH:mm:ss；解析失败时退回文件名 */
  timeText(): string {
    if (this.timeMs <= 0) {
      return this.fileName;
    }
    const d: Date = new Date(this.timeMs);
    return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} `
      + `${pad2(d.getHours())}:${pad2(d.getMinutes())}:${pad2(d.getSeconds())}`;
  }

  /** 摘要为空时的兜底文案 */
  displayReason(): string {
    return this.reason.length > 0 ? this.reason : '（无摘要）';
  }
}

/** 崩溃文件扩展名 */
export const CRASH_FILE_EXT: string = '.log';

/** 默认保留条数（超出删最老的） */
export const CRASH_MAX_FILES: number = 20;

/** 记录文本最大长度（防超长堆栈把文件写到几 MB） */
export const CRASH_MAX_CHARS: number = 64 * 1024;

/** 崩溃记录写入时用到的环境信息 */
export class CrashContext {
  /** 应用版本（如 1.0.0） */
  versionName: string = '';
  /** 设备型号 */
  deviceModel: string = '';
  /** 系统版本 */
  osVersion: string = '';
  /** 当前页面/场景（可空） */
  scene: string = '';

  constructor(versionName: string = '', deviceModel: string = '', osVersion: string = '',
    scene: string = '') {
    this.versionName = versionName;
    this.deviceModel = deviceModel;
    this.osVersion = osVersion;
    this.scene = scene;
  }
}

/**
 * 生成崩溃记录文本。
 *
 * 格式刻意做成「第一行是原因，后面是分段详情」：
 * 列表页只取第一行当摘要，详情页原样显示 —— 这样不需要额外解析整个文件。
 */
export function buildCrashText(reason: string, stack: string, ctx: CrashContext,
  timeMs: number): string {
  const lines: string[] = [];
  const head: string = oneLine(reason);
  lines.push(head.length > 0 ? head : '未知错误');
  lines.push('');
  lines.push(`时间：${formatTime(timeMs)}`);
  if (ctx.versionName.length > 0) {
    lines.push(`版本：${ctx.versionName}`);
  }
  if (ctx.deviceModel.length > 0) {
    lines.push(`设备：${ctx.deviceModel}`);
  }
  if (ctx.osVersion.length > 0) {
    lines.push(`系统：${ctx.osVersion}`);
  }
  if (ctx.scene.length > 0) {
    lines.push(`场景：${ctx.scene}`);
  }
  lines.push('');
  lines.push('堆栈：');
  lines.push(stack === null || stack === undefined || stack.length === 0 ? '（无堆栈信息）' : stack);
  let text: string = lines.join('\n');
  if (text.length > CRASH_MAX_CHARS) {
    // 截断时保留开头（原因 + 信息）和结尾（堆栈最深处），中间省略
    const keepHead: number = Math.floor(CRASH_MAX_CHARS * 0.4);
    const keepTail: number = CRASH_MAX_CHARS - keepHead - 40;
    text = `${text.substring(0, keepHead)}\n…（中间省略 ${text.length - keepHead - keepTail} 字符）…\n`
      + text.substring(text.length - keepTail);
  }
  return text;
}

/** 从记录文本里取摘要（第一行） */
export function reasonOf(text: string): string {
  const s: string = text === null || text === undefined ? '' : text;
  const nl: number = s.indexOf('\n');
  const first: string = nl >= 0 ? s.substring(0, nl) : s;
  return oneLine(first);
}

/** 时间戳 → 文件名（yyyy-MM-dd-HH-mm-ss[.log]，不含扩展名） */
export function crashFileBase(timeMs: number): string {
  const d: Date = new Date(timeMs);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}-`
    + `${pad2(d.getHours())}-${pad2(d.getMinutes())}-${pad2(d.getSeconds())}`;
}

/**
 * 生成不与已有文件重名的文件名。
 *
 * @param timeMs   崩溃时间
 * @param existing 已存在的文件名集合
 */
export function uniqueCrashFileName(timeMs: number, existing: string[]): string {
  const base: string = crashFileBase(timeMs);
  const taken: Set<string> = new Set<string>();
  for (let i = 0; i < existing.length; i++) {
    taken.add(existing[i]);
  }
  let candidate: string = base + CRASH_FILE_EXT;
  let n: number = 2;
  while (taken.has(candidate)) {
    candidate = `${base}-${n}${CRASH_FILE_EXT}`;
    n += 1;
    if (n > 999) {
      break;
    }
  }
  return candidate;
}

/**
 * 从文件名解析时间戳（ms）。解析失败返回 0。
 * 支持 `2026-11-28-13-45-02.log` 与带 `-2` 后缀的形式。
 */
export function parseCrashFileName(fileName: string): number {
  if (fileName === null || fileName === undefined) {
    return 0;
  }
  const m: RegExpMatchArray | null =
    fileName.match(/^(\d{4})-(\d{2})-(\d{2})-(\d{2})-(\d{2})-(\d{2})(?:-\d+)?\.log$/);
  if (m === null) {
    return 0;
  }
  const year: number = Number(m[1]);
  const month: number = Number(m[2]);
  const day: number = Number(m[3]);
  const hour: number = Number(m[4]);
  const minute: number = Number(m[5]);
  const second: number = Number(m[6]);
  if (month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59 || second > 59) {
    return 0;
  }
  return new Date(year, month - 1, day, hour, minute, second).getTime();
}

/**
 * 归一化文件列表：只留崩溃日志、按时间**新的在前**、填好时间与大小。
 *
 * @param files 目录里的文件名（可能混着别的文件）
 * @param sizeOf 取文件大小（由调用方注入，纯逻辑不碰文件系统）
 */
export function buildRecordList(files: string[], sizeOf: (name: string) => number): CrashRecord[] {
  const out: CrashRecord[] = [];
  for (let i = 0; i < files.length; i++) {
    const name: string = files[i];
    if (!name.endsWith(CRASH_FILE_EXT)) {
      continue;
    }
    const timeMs: number = parseCrashFileName(name);
    if (timeMs <= 0) {
      // 名字不是我们写的格式（用户手动丢进来的文件）也不展示，避免误删
      continue;
    }
    const record: CrashRecord = new CrashRecord(name);
    record.timeMs = timeMs;
    record.bytes = Math.max(0, sizeOf(name));
    out.push(record);
  }
  out.sort((a: CrashRecord, b: CrashRecord): number => b.timeMs - a.timeMs);
  return out;
}

/** 超出保留上限时要删的文件（最老的先删） */
export function filesToTrim(records: CrashRecord[], maxFiles: number): string[] {
  const cap: number = maxFiles > 0 ? Math.floor(maxFiles) : CRASH_MAX_FILES;
  if (records.length <= cap) {
    return [];
  }
  // records 已按新的在前，尾部是要删的
  const out: string[] = [];
  for (let i = cap; i < records.length; i++) {
    out.push(records[i].fileName);
  }
  return out;
}

/** 字节格式化 */
export function formatSize(bytes: number): string {
  const b: number = bytes < 0 || Number.isNaN(bytes) ? 0 : bytes;
  if (b < 1024) {
    return `${Math.round(b)} B`;
  }
  const kb: number = b / 1024;
  if (kb < 1024) {
    return `${Math.round(kb * 10) / 10} KB`;
  }
  return `${Math.round((kb / 1024) * 10) / 10} MB`;
}

/** 时间格式化（秒级） */
export function formatTime(timeMs: number): string {
  if (timeMs <= 0) {
    return '未知时间';
  }
  const d: Date = new Date(timeMs);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} `
    + `${pad2(d.getHours())}:${pad2(d.getMinutes())}:${pad2(d.getSeconds())}`;
}

/** 复制到剪贴板的整段文本（带来源标注，方便用户贴到 issue 里） */
export function clipboardText(record: CrashRecord, content: string): string {
  const head: string = `【崩溃报告】${record.timeText()} · ${record.fileName}`;
  return `${head}\n${'─'.repeat(24)}\n${content}`;
}

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

function oneLine(text: string): string {
  const s: string = text === null || text === undefined ? '' : text;
  return s.replace(/[\r\n]+/g, ' ').trim();
}
