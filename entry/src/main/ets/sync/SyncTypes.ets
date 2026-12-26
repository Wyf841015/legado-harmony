/**
 * 同步体系的数据契约与纯逻辑。
 *
 * 设计目标：把「跨设备续读」从单一的分布式 KV 扩展成可插拔的统一同步层：
 *   · localKv —— 保留原有分布式 KV（同账号鸿蒙设备，进度 + 划线快照）；
 *   · webdav  —— 复用已有 WebDAV 账号，在独立 sync/ 子目录写轻量快照（进度/划线/设备清单）；
 *   · kosync  —— 兼容 KOReader KOSync REST 协议（只同步阅读百分比，有损但可跨平台）。
 *
 * 本文件**只放纯数据与纯函数**，不引用 @kit.*，便于 Node 侧静态与逻辑单测。
 * 身份口径沿用 core/BookProgress：书名 + 作者（跨源不变），key 用 FNV-1a 32 位，
 * 载荷里仍带 name/author，读出时二次校验，避免 hash 撞键套错书。
 */

/** 同步后端 */
export enum SyncBackend {
  LOCAL_KV = 'localKv',
  WEBDAV = 'webdav',
  KOSYNC = 'kosync'
}

/** 冲突策略 */
export enum ConflictPolicy {
  /** 按时间戳取较新（默认，1 秒容差） */
  NEWEST = 'newest',
  /** 本地优先，只上传不覆盖 */
  LOCAL = 'local',
  /** 远端优先，只采用远端 */
  REMOTE = 'remote'
}

/** 同步方向 */
export enum SyncDirection {
  BOTH = 'both',
  PUSH = 'push',
  PULL = 'pull'
}

export const SYNC_SCHEMA_VERSION: number = 1;
/** 轻量快照上限：超过则拒绝上传，避免把全量划线塞进 WebDAV 影响备份配额 */
export const SYNC_MAX_SNAPSHOT_BYTES: number = 2 * 1024 * 1024;
/** 设备清单最多保留的设备数 */
export const SYNC_MAX_DEVICES: number = 20;
/** 自动同步节流窗口（毫秒），防止每次翻页都 PUT */
export const SYNC_AUTO_THROTTLE_MS: number = 30 * 1000;
/** 冲突判定的时间容差（毫秒） */
export const SYNC_TIME_TOLERANCE_MS: number = 1000;

/** 参与同步的设备 */
export interface SyncDevice {
  id: string;
  name: string;
  platform: string;
  /** 最近一次同步时间（毫秒） */
  lastSyncAt: number;
  /** 最近一次同步的章节索引，-1 表示未知 */
  lastChapter: number;
}

/** 单本书的进度快照 */
export interface SyncProgressEntry {
  name: string;
  author: string;
  chapterIndex: number;
  chapterPos: number;
  chapterTime: number;
  chapterTitle: string;
  updatedAt: number;
}

/** 单本书的划线快照 */
export interface SyncAnnotationEntry {
  name: string;
  author: string;
  updatedAt: number;
  json: string;
}

/** 轻量同步快照（WebDAV 与本地 KV 共用） */
export interface SyncSnapshot {
  schema: number;
  device: SyncDevice;
  updatedAt: number;
  progress: SyncProgressEntry[];
  annotations: SyncAnnotationEntry[];
  devices: SyncDevice[];
}

/** 单次同步结果 */
export interface SyncOutcome {
  ok: boolean;
  backend: SyncBackend;
  direction: SyncDirection;
  pushed: number;
  pulled: number;
  message: string;
  devices: SyncDevice[];
  at: number;
}

/** 同步配置 */
export interface SyncConfig {
  backend: SyncBackend;
  autoSync: boolean;
  policy: ConflictPolicy;
  deviceId: string;
  deviceName: string;
  kosyncBaseUrl: string;
  kosyncApiKey: string;
}

/** 合并结果（显式 interface，避免 ArkTS 禁止内联对象类型） */
export interface ProgressMergeResult {
  entries: SyncProgressEntry[];
  adopted: number;
}

export interface AnnotationMergeResult {
  entries: SyncAnnotationEntry[];
  adopted: number;
}

/** 稳定键：FNV-1a 32 位，与 CrossDeviceProgress.keyOf 同口径 */
export function syncKeyOf(name: string, author: string): string {
  const raw: string = name + '\u0000' + author;
  let h: number = 2166136261;
  for (let i: number = 0; i < raw.length; i++) {
    h ^= raw.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return (h >>> 0).toString(36);
}

/** 判断远端值是否应被采用（冲突策略核心） */
export function shouldAdopt(localTime: number, remoteTime: number, policy: ConflictPolicy): boolean {
  if (policy === ConflictPolicy.LOCAL) {
    return false;
  }
  if (policy === ConflictPolicy.REMOTE) {
    return remoteTime > 0;
  }
  if (localTime <= 0) {
    return remoteTime > 0;
  }
  return remoteTime > localTime + SYNC_TIME_TOLERANCE_MS;
}

/** 合并设备清单：按 id 去重、保留较新 lastSyncAt、按时间倒序 */
export function mergeDevices(local: SyncDevice[], remote: SyncDevice[]): SyncDevice[] {
  const byId: Map<string, SyncDevice> = new Map<string, SyncDevice>();
  const all: SyncDevice[] = local.concat(remote);
  for (let i: number = 0; i < all.length; i++) {
    const d: SyncDevice = all[i];
    if (d.id.length === 0) {
      continue;
    }
    const prev: SyncDevice | undefined = byId.get(d.id);
    if (prev === undefined || d.lastSyncAt > prev.lastSyncAt) {
      byId.set(d.id, d);
    }
  }
  const out: SyncDevice[] = [];
  byId.forEach((value: SyncDevice): void => { out.push(value); });
  out.sort((a: SyncDevice, b: SyncDevice): number => b.lastSyncAt - a.lastSyncAt);
  return out.length > SYNC_MAX_DEVICES ? out.slice(0, SYNC_MAX_DEVICES) : out;
}

/** 合并进度列表：按书名+作者定位，按冲突策略决定采用哪一侧 */
export function mergeProgress(local: SyncProgressEntry[], remote: SyncProgressEntry[],
  policy: ConflictPolicy): ProgressMergeResult {
  const byKey: Map<string, SyncProgressEntry> = new Map<string, SyncProgressEntry>();
  for (let i: number = 0; i < local.length; i++) {
    byKey.set(syncKeyOf(local[i].name, local[i].author), local[i]);
  }
  let adopted: number = 0;
  for (let i: number = 0; i < remote.length; i++) {
    const r: SyncProgressEntry = remote[i];
    const key: string = syncKeyOf(r.name, r.author);
    const l: SyncProgressEntry | undefined = byKey.get(key);
    const localTime: number = l !== undefined ? l.updatedAt : 0;
    if (shouldAdopt(localTime, r.updatedAt, policy)) {
      byKey.set(key, r);
      adopted++;
    }
  }
  const entries: SyncProgressEntry[] = [];
  byKey.forEach((value: SyncProgressEntry): void => { entries.push(value); });
  const result: ProgressMergeResult = { entries: entries, adopted: adopted };
  return result;
}

/** 合并划线快照：按书名+作者定位，按冲突策略决定采用哪一侧 */
export function mergeAnnotations(local: SyncAnnotationEntry[], remote: SyncAnnotationEntry[],
  policy: ConflictPolicy): AnnotationMergeResult {
  const byKey: Map<string, SyncAnnotationEntry> = new Map<string, SyncAnnotationEntry>();
  for (let i: number = 0; i < local.length; i++) {
    byKey.set(syncKeyOf(local[i].name, local[i].author), local[i]);
  }
  let adopted: number = 0;
  for (let i: number = 0; i < remote.length; i++) {
    const r: SyncAnnotationEntry = remote[i];
    const key: string = syncKeyOf(r.name, r.author);
    const l: SyncAnnotationEntry | undefined = byKey.get(key);
    const localTime: number = l !== undefined ? l.updatedAt : 0;
    if (shouldAdopt(localTime, r.updatedAt, policy)) {
      byKey.set(key, r);
      adopted++;
    }
  }
  const entries: SyncAnnotationEntry[] = [];
  byKey.forEach((value: SyncAnnotationEntry): void => { entries.push(value); });
  const result: AnnotationMergeResult = { entries: entries, adopted: adopted };
  return result;
}

/** 造空快照 */
export function emptySnapshot(device: SyncDevice): SyncSnapshot {
  return {
    schema: SYNC_SCHEMA_VERSION,
    device: device,
    updatedAt: Date.now(),
    progress: [],
    annotations: [],
    devices: [device]
  };
}

/** 序列化快照；超过上限返回空串 */
export function serializeSnapshot(snap: SyncSnapshot): string {
  const text: string = JSON.stringify(snap);
  if (text.length * 2 > SYNC_MAX_SNAPSHOT_BYTES) {
    return '';
  }
  return text;
}

/** 从远端文本解析快照；字段逐项校验，任何脏数据返回 null */
export function parseSnapshot(text: string): SyncSnapshot | null {
  if (text.length === 0 || text.length * 2 > SYNC_MAX_SNAPSHOT_BYTES) {
    return null;
  }
  try {
    const obj = JSON.parse(text) as Record<string, ESObject>;
    if (obj === null || typeof obj !== 'object') {
      return null;
    }
    const schema: number = typeof obj.schema === 'number' ? obj.schema as number : 0;
    if (schema !== SYNC_SCHEMA_VERSION) {
      return null;
    }
    const device: SyncDevice | null = parseDevice(obj.device);
    if (device === null) {
      return null;
    }
    const progress: SyncProgressEntry[] = [];
    if (Array.isArray(obj.progress)) {
      const rows: ESObject[] = obj.progress as ESObject[];
      for (let i: number = 0; i < rows.length; i++) {
        const p: SyncProgressEntry | null = parseProgressEntry(rows[i]);
        if (p !== null) {
          progress.push(p);
        }
      }
    }
    const annotations: SyncAnnotationEntry[] = [];
    if (Array.isArray(obj.annotations)) {
      const rows: ESObject[] = obj.annotations as ESObject[];
      for (let i: number = 0; i < rows.length; i++) {
        const a: SyncAnnotationEntry | null = parseAnnotationEntry(rows[i]);
        if (a !== null) {
          annotations.push(a);
        }
      }
    }
    const devices: SyncDevice[] = [];
    if (Array.isArray(obj.devices)) {
      const rows: ESObject[] = obj.devices as ESObject[];
      for (let i: number = 0; i < rows.length; i++) {
        const d: SyncDevice | null = parseDevice(rows[i]);
        if (d !== null) {
          devices.push(d);
        }
      }
    }
    const updatedAt: number = typeof obj.updatedAt === 'number' ? obj.updatedAt as number : 0;
    return {
      schema: schema, device: device, updatedAt: updatedAt,
      progress: progress, annotations: annotations, devices: mergeDevices(devices, [device])
    };
  } catch (e) {
    return null;
  }
}

function parseDevice(raw: ESObject): SyncDevice | null {
  if (raw === null || typeof raw !== 'object') {
    return null;
  }
  const o = raw as Record<string, ESObject>;
  const id: string = typeof o.id === 'string' ? o.id as string : '';
  if (id.length === 0) {
    return null;
  }
  return {
    id: id,
    name: typeof o.name === 'string' ? o.name as string : '',
    platform: typeof o.platform === 'string' ? o.platform as string : '',
    lastSyncAt: typeof o.lastSyncAt === 'number' ? o.lastSyncAt as number : 0,
    lastChapter: typeof o.lastChapter === 'number' ? o.lastChapter as number : -1
  };
}

function parseProgressEntry(raw: ESObject): SyncProgressEntry | null {
  if (raw === null || typeof raw !== 'object') {
    return null;
  }
  const o = raw as Record<string, ESObject>;
  const name: string = typeof o.name === 'string' ? o.name as string : '';
  const author: string = typeof o.author === 'string' ? o.author as string : '';
  if (name.length === 0) {
    return null;
  }
  return {
    name: name,
    author: author,
    chapterIndex: typeof o.chapterIndex === 'number' ? o.chapterIndex as number : 0,
    chapterPos: typeof o.chapterPos === 'number' ? o.chapterPos as number : 0,
    chapterTime: typeof o.chapterTime === 'number' ? o.chapterTime as number : 0,
    chapterTitle: typeof o.chapterTitle === 'string' ? o.chapterTitle as string : '',
    updatedAt: typeof o.updatedAt === 'number' ? o.updatedAt as number : 0
  };
}

function parseAnnotationEntry(raw: ESObject): SyncAnnotationEntry | null {
  if (raw === null || typeof raw !== 'object') {
    return null;
  }
  const o = raw as Record<string, ESObject>;
  const name: string = typeof o.name === 'string' ? o.name as string : '';
  const author: string = typeof o.author === 'string' ? o.author as string : '';
  const json: string = typeof o.json === 'string' ? o.json as string : '';
  if (name.length === 0 || json.length === 0) {
    return null;
  }
  return {
    name: name, author: author, json: json,
    updatedAt: typeof o.updatedAt === 'number' ? o.updatedAt as number : 0
  };
}

/** 由备份目录推导同步目录，并清洗路径穿越字符 */
export function syncSubDir(baseDir: string): string {
  const parts: string[] = baseDir.replace(/\\/g, '/').split('/');
  const safe: string[] = [];
  for (let i: number = 0; i < parts.length; i++) {
    const seg: string = parts[i].trim();
    if (seg.length === 0 || seg === '.' || seg === '..') {
      continue;
    }
    safe.push(seg.replace(/[^A-Za-z0-9_\-\u4e00-\u9fa5]/g, '_').substring(0, 32));
  }
  safe.push('sync');
  return safe.join('/');
}

/** KOSync 百分比换算（0~1），chapterCount <= 0 时返回 0 */
export function percentageOf(chapterIndex: number, chapterCount: number): number {
  if (chapterCount <= 0) {
    return 0;
  }
  const p: number = chapterIndex / chapterCount;
  return Number.isFinite(p) ? Math.max(0, Math.min(1, p)) : 0;
}

/** 百分比反推章节索引（有损，仅 KOSync 使用） */
export function chapterIndexOf(percentage: number, chapterCount: number): number {
  if (chapterCount <= 0 || !Number.isFinite(percentage)) {
    return 0;
  }
  const p: number = Math.max(0, Math.min(1, percentage));
  return Math.min(chapterCount - 1, Math.floor(p * chapterCount));
}

/** 校验 KOSync 服务地址（只允许 http/https，去掉尾斜杠） */
export function normalizeKoSyncUrl(url: string): string {
  let base: string = url.trim();
  const lower: string = base.toLowerCase();
  if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
    return '';
  }
  while (base.endsWith('/')) {
    base = base.substring(0, base.length - 1);
  }
  return base;
}

/** 造同步结果 */
export function syncOutcome(ok: boolean, backend: SyncBackend, direction: SyncDirection,
  message: string, pushed: number, pulled: number, devices: SyncDevice[]): SyncOutcome {
  return {
    ok: ok, backend: backend, direction: direction, message: message,
    pushed: pushed, pulled: pulled, devices: devices, at: Date.now()
  };
}
