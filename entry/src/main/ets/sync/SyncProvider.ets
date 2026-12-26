/**
 * 同步后端实现：本地分布式 KV / WebDAV 轻量快照 / KOSync REST 协议。
 *
 * 三个后端共享同一份数据契约（SyncTypes.ets），但能力边界不同，绝不假装等价：
 *   · LocalKvProvider     —— 进度 + 划线快照，限同账号鸿蒙设备；
 *   · WebDavSyncProvider  —— 复用已有 WebDAV 账号，在独立 sync/ 子目录写单份轻量快照；
 *   · KoSyncProvider      —— 标准 KOSync /syncs/progress/{document} 端点，只同步阅读百分比，
 *                            不支持划线与设备清单推送（协议本身没有这些字段）。
 *
 * 所有网络失败一律转成带中文说明的结果，不抛到阅读主链。
 */
import { http } from '@kit.NetworkKit';
import { common } from '@kit.AbilityKit';
import { AppPrefs } from '../utils/AppPrefs';
import { Codec } from '../utils/Codec';
import { CrossDeviceProgress, AnnotationSnapshot } from '../utils/CrossDeviceProgress';
import { BookProgress } from '../core/BookProgress';
import { WebDavClient, WebDavConfig, WebDavResult } from '../backup/BackupManager';
import {
  SyncAnnotationEntry, SyncBackend, SyncConfig, SyncDevice, SyncOutcome, SyncProgressEntry,
  SyncSnapshot, ConflictPolicy, SyncDirection, chapterIndexOf, mergeAnnotations,
  mergeDevices, mergeProgress, normalizeKoSyncUrl, parseSnapshot, percentageOf, serializeSnapshot,
  syncOutcome, syncSubDir
} from './SyncTypes';

/** 同步后端统一接口 */
export interface SyncProvider {
  readonly backend: SyncBackend;
  check(): Promise<boolean>;
  push(snap: SyncSnapshot, policy: ConflictPolicy): Promise<SyncOutcome>;
  pull(): Promise<SyncSnapshot | null>;
  listDevices(): Promise<SyncDevice[]>;
}

/** 设备清单缓存键（KOSync 协议无设备列表端点，本地累积） */
export const PREF_SYNC_DEVICES: string = 'sync.knownDevices';
/** 设备名键 */
export const PREF_SYNC_DEVICE_NAME: string = 'sync.deviceName';
/** 设备 ID 键 */
export const PREF_SYNC_DEVICE_ID: string = 'sync.deviceId';

/** 读本机稳定设备 ID / 名称 */
export async function loadDevice(ctx: common.Context): Promise<SyncDevice> {
  let id: string = await AppPrefs.getString(ctx, PREF_SYNC_DEVICE_ID, '');
  if (id.length === 0) {
    id = `legado-${Date.now().toString(36)}-${Math.floor(Math.random() * 0xffff).toString(36)}`;
    await AppPrefs.setString(ctx, PREF_SYNC_DEVICE_ID, id);
  }
  const name: string = await AppPrefs.getString(ctx, PREF_SYNC_DEVICE_NAME, '');
  return {
    id: id,
    name: name.length > 0 ? name : '本机鸿蒙设备',
    platform: 'HarmonyOS',
    lastSyncAt: Date.now(),
    lastChapter: -1
  };
}

/** 读写本机累积的设备清单 */
export async function loadKnownDevices(ctx: common.Context): Promise<SyncDevice[]> {
  const raw: string = await AppPrefs.getString(ctx, PREF_SYNC_DEVICES, '[]');
  if (raw.length === 0) {
    return [];
  }
  try {
    const arr: Array<Record<string, ESObject>> =
      JSON.parse(raw) as Array<Record<string, ESObject>>;
    if (!Array.isArray(arr)) {
      return [];
    }
    const out: SyncDevice[] = [];
    for (let i: number = 0; i < arr.length; i++) {
      const o: Record<string, ESObject> = arr[i];
      if (typeof o.id !== 'string' || (o.id as string).length === 0) {
        continue;
      }
      out.push({
        id: o.id as string,
        name: typeof o.name === 'string' ? o.name as string : '',
        platform: typeof o.platform === 'string' ? o.platform as string : '',
        lastSyncAt: typeof o.lastSyncAt === 'number' ? o.lastSyncAt as number : 0,
        lastChapter: typeof o.lastChapter === 'number' ? o.lastChapter as number : -1
      });
    }
    return out;
  } catch (e) {
    return [];
  }
}

export async function saveKnownDevices(ctx: common.Context, devices: SyncDevice[]): Promise<void> {
  await AppPrefs.setString(ctx, PREF_SYNC_DEVICES, JSON.stringify(devices));
}

// ─────────────────────────── 1. 本地分布式 KV ───────────────────────────

export class LocalKvProvider implements SyncProvider {
  readonly backend: SyncBackend = SyncBackend.LOCAL_KV;
  private ctx: common.Context;

  constructor(ctx: common.Context) {
    this.ctx = ctx;
  }

  async check(): Promise<boolean> {
    return CrossDeviceProgress.init(this.ctx);
  }

  async push(snap: SyncSnapshot, policy: ConflictPolicy): Promise<SyncOutcome> {
    let count: number = 0;
    for (let i: number = 0; i < snap.progress.length; i++) {
      const e: SyncProgressEntry = snap.progress[i];
      const p: BookProgress = BookProgress.of(e.name, e.author, e.chapterIndex, e.chapterPos,
        e.updatedAt, e.chapterTitle);
      await CrossDeviceProgress.write(this.ctx, p);
      count++;
    }
    for (let i: number = 0; i < snap.annotations.length; i++) {
      const a: SyncAnnotationEntry = snap.annotations[i];
      await CrossDeviceProgress.writeAnnotations(this.ctx, a.name, a.author, a.json, a.updatedAt);
      count++;
    }
    return syncOutcome(true, this.backend, SyncDirection.PUSH,
      `已写入本地分布式 KV（${count} 项）`, count, 0, snap.devices);
  }

  /** 本地 KV 按书名逐本读取，不提供全量枚举 */
  async pull(): Promise<SyncSnapshot | null> {
    return null;
  }

  async listDevices(): Promise<SyncDevice[]> {
    return loadKnownDevices(this.ctx);
  }
}

// ─────────────────────────── 2. WebDAV 轻量快照 ───────────────────────────

/** 同步快照文件名（固定名，与备份文件名体系完全隔离） */
export const SYNC_SNAPSHOT_FILE: string = 'sync-snapshot.json';

export class WebDavSyncProvider implements SyncProvider {
  readonly backend: SyncBackend = SyncBackend.WEBDAV;
  private ctx: common.Context;
  private client: WebDavClient;

  /** 由备份页已加载的 WebDavConfig 构造（含密码），不重复读盘 */
  constructor(ctx: common.Context, dav: WebDavConfig) {
    this.ctx = ctx;
    this.client = new WebDavClient(WebDavSyncProvider.syncConfigOf(dav));
  }

  /** 由备份目录推导同步目录（独立子目录，隔离全量备份文件） */
  static syncConfigOf(dav: WebDavConfig): WebDavConfig {
    const cfg: WebDavConfig = new WebDavConfig();
    cfg.baseUrl = dav.baseUrl;
    cfg.username = dav.username;
    cfg.password = dav.password;
    cfg.deviceName = dav.deviceName;
    cfg.remoteDir = syncSubDir(dav.remoteDir);
    cfg.connectTimeout = dav.connectTimeout;
    cfg.readTimeout = dav.readTimeout;
    return cfg;
  }

  async check(): Promise<boolean> {
    const r: WebDavResult = await this.client.check();
    return r.ok;
  }

  async pull(): Promise<SyncSnapshot | null> {
    const r: WebDavResult = await this.client.download(SYNC_SNAPSHOT_FILE);
    if (!r.ok) {
      return null;
    }
    return parseSnapshot(r.body);
  }

  async push(snap: SyncSnapshot, policy: ConflictPolicy): Promise<SyncOutcome> {
    const remote: SyncSnapshot | null = await this.pull();
    if (remote !== null) {
      const pm = mergeProgress(remote.progress, snap.progress, policy);
      const am = mergeAnnotations(remote.annotations, snap.annotations, policy);
      snap.progress = pm.entries;
      snap.annotations = am.entries;
      snap.devices = mergeDevices(remote.devices, mergeDevices(snap.devices, [snap.device]));
      snap.updatedAt = Date.now();
    }
    const text: string = serializeSnapshot(snap);
    if (text.length === 0) {
      return syncOutcome(false, this.backend, SyncDirection.PUSH,
        '同步快照超过 2MB 上限，请清理划线后重试', 0, 0, snap.devices);
    }
    const r: WebDavResult = await this.client.upload(SYNC_SNAPSHOT_FILE, text,
      'application/json; charset=utf-8');
    if (!r.ok) {
      return syncOutcome(false, this.backend, SyncDirection.PUSH, r.message, 0, 0, snap.devices);
    }
    return syncOutcome(true, this.backend, SyncDirection.PUSH,
      '已上传同步快照', snap.progress.length + snap.annotations.length, 0, snap.devices);
  }

  async listDevices(): Promise<SyncDevice[]> {
    const snap: SyncSnapshot | null = await this.pull();
    return snap === null ? loadKnownDevices(this.ctx) : snap.devices;
  }
}

// ─────────────────────────── 3. KOSync REST 协议 ───────────────────────────

/** KOSync 单条进度回执 */
export interface KoSyncProgress {
  book: string;
  percentage: number;
  device: string;
  deviceId: string;
  timestamp: number;
}

/** KOSync 上传请求体（显式 interface，满足 ArkTS 对象字面量约束） */
export interface KoSyncPayload {
  percentage: number;
  device: string;
  device_id: string;
  timestamp: number;
}

/** KOSync 协议客户端（GET/PUT /syncs/progress/{document}，Authorization: token <apikey>） */
export class KoSyncProvider implements SyncProvider {
  readonly backend: SyncBackend = SyncBackend.KOSYNC;
  private ctx: common.Context;
  private config: SyncConfig;

  constructor(ctx: common.Context, config: SyncConfig) {
    this.ctx = ctx;
    this.config = config;
  }

  /** 书籍标识：书名+作者的 MD5（与 KOReader 的 document 同形态，32 位小写 hex） */
  static documentId(name: string, author: string): string {
    return Codec.md5(`${name}\u0000${author}`);
  }

  private baseUrl(): string {
    return normalizeKoSyncUrl(this.config.kosyncBaseUrl);
  }

  private async request(method: http.RequestMethod, document: string, body: string): Promise<WebDavResult> {
    const base: string = this.baseUrl();
    if (base.length === 0 || this.config.kosyncApiKey.length === 0) {
      return { ok: false, code: 0, message: 'KOSync 服务地址或 API Key 未配置', body: '' };
    }
    const headers: Record<string, string> = {};
    headers['Authorization'] = `token ${this.config.kosyncApiKey}`;
    headers['Accept'] = 'application/json';
    headers['Content-Type'] = 'application/json';
    const options: http.HttpRequestOptions = {
      method: method,
      header: headers,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 10000,
      readTimeout: 15000,
      usingCache: false
    };
    if (body.length > 0) {
      options.body = body;
    }
    const req = http.createHttp();
    try {
      const resp: http.HttpResponse = await req.request(`${base}/syncs/progress/${document}`, options);
      const code: number = resp.responseCode as number;
      const text: string = typeof resp.result === 'string' ? resp.result as string : '';
      return { ok: code >= 200 && code < 300, code: code, message: '', body: text };
    } catch (e) {
      const err: Error = e as Error;
      return { ok: false, code: 0, message: `KOSync 请求失败：${err.message}`, body: '' };
    } finally {
      try {
        req.destroy();
      } catch (ignore) {
      }
    }
  }

  async check(): Promise<boolean> {
    const base: string = this.baseUrl();
    if (base.length === 0 || this.config.kosyncApiKey.length === 0) {
      return false;
    }
    // 用一个不存在的 document 探测鉴权：401/403 说明服务通但密钥错，404 说明鉴权通过
    const r: WebDavResult = await this.request(http.RequestMethod.GET,
      KoSyncProvider.documentId('__legado_probe__', '__probe__'), '');
    return r.code === 404 || r.ok;
  }

  /** 读取单本书的百分比进度 */
  async readProgress(name: string, author: string): Promise<KoSyncProgress | null> {
    const r: WebDavResult = await this.request(http.RequestMethod.GET,
      KoSyncProvider.documentId(name, author), '');
    if (!r.ok || r.body.length === 0) {
      return null;
    }
    return KoSyncProvider.parseProgress(r.body);
  }

  /** 写入单本书的百分比进度 */
  async writeProgress(name: string, author: string, percentage: number,
    device: SyncDevice): Promise<KoSyncProgress | null> {
    const payload: KoSyncPayload = {
      percentage: percentage,
      device: device.name,
      device_id: device.id,
      timestamp: Date.now()
    };
    const r: WebDavResult = await this.request(http.RequestMethod.PUT,
      KoSyncProvider.documentId(name, author), JSON.stringify(payload));
    if (!r.ok) {
      return null;
    }
    const parsed: KoSyncProgress | null = r.body.length > 0
      ? KoSyncProvider.parseProgress(r.body) : null;
    if (parsed !== null) {
      const d: SyncDevice = {
        id: parsed.deviceId, name: parsed.device, platform: 'KOSync',
        lastSyncAt: parsed.timestamp, lastChapter: -1
      };
      await this.rememberDevice(d);
    }
    return parsed;
  }

  private static parseProgress(text: string): KoSyncProgress | null {
    try {
      const o: Record<string, ESObject> = JSON.parse(text) as Record<string, ESObject>;
      const pct: number = typeof o.percentage === 'number' ? o.percentage as number : 0;
      let ts: number = typeof o.timestamp === 'number' ? o.timestamp as number : 0;
      // 部分服务端用秒级时间戳，统一归一化到毫秒
      if (ts > 0 && ts < 1e11) {
        ts = ts * 1000;
      }
      return {
        book: typeof o.book === 'string' ? o.book as string : '',
        percentage: Number.isFinite(pct) ? Math.max(0, Math.min(1, pct)) : 0,
        device: typeof o.device === 'string' ? o.device as string : '',
        deviceId: typeof o.device_id === 'string' ? o.device_id as string : '',
        timestamp: ts
      };
    } catch (e) {
      return null;
    }
  }

  private async rememberDevice(d: SyncDevice): Promise<void> {
    const list: SyncDevice[] = mergeDevices(await loadKnownDevices(this.ctx), [d]);
    await saveKnownDevices(this.ctx, list);
  }

  async pull(): Promise<SyncSnapshot | null> {
    return null;
  }

  async listDevices(): Promise<SyncDevice[]> {
    return loadKnownDevices(this.ctx);
  }

  /**
   * KOSync 无全量快照端点：把快照中 updatedAt 最大的一条进度按百分比推送。
   * 章节数由调用方通过 SyncManager 传入（存于最新条目的 chapterTitle 之外不污染数据，
   * 这里用 snapshot 的 device.lastChapter 作为章节总数提示，缺省 0 时按 1 折算）。
   */
  async push(snap: SyncSnapshot, policy: ConflictPolicy): Promise<SyncOutcome> {
    if (snap.progress.length === 0) {
      return syncOutcome(false, this.backend, SyncDirection.PUSH, '没有可同步的阅读进度',
        0, 0, await this.listDevices());
    }
    let latest: SyncProgressEntry = snap.progress[0];
    for (let i: number = 1; i < snap.progress.length; i++) {
      if (snap.progress[i].updatedAt > latest.updatedAt) {
        latest = snap.progress[i];
      }
    }
    const count: number = Math.max(1, snap.device.lastChapter);
    const pct: number = percentageOf(latest.chapterIndex, count);
    const result: KoSyncProgress | null = await this.writeProgress(latest.name, latest.author,
      pct, snap.device);
    if (result === null) {
      return syncOutcome(false, this.backend, SyncDirection.PUSH,
        'KOSync 上传失败，请检查服务地址与 API Key', 0, 0, await this.listDevices());
    }
    return syncOutcome(true, this.backend, SyncDirection.PUSH,
      `已同步《${latest.name}》进度 ${Math.round(pct * 100)}%（KOSync 仅百分比）`,
      1, 0, await this.listDevices());
  }

  /** 按百分比折算成 BookProgress，供阅读页采用（保留远端原始 timestamp） */
  static toProgress(entry: SyncProgressEntry, pct: number, chapterCount: number,
    updatedAt: number): BookProgress {
    const idx: number = chapterIndexOf(pct, chapterCount);
    return BookProgress.of(entry.name, entry.author, idx, 0, updatedAt, '');
  }
}

