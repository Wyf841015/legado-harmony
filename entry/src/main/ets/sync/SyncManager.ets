/**
 * 统一同步调度器。
 *
 * 阅读主链只跟本类打交道，不再直接依赖具体后端：
 *   · pushProgress / pullProgress —— 替代 ReaderPage 里直接调 CrossDeviceProgress.write/read；
 *   · pushAnnotations / pullAnnotations —— 替代 MarkingViewModel 的直连调用；
 *   · sync(ctx, direction, auto) —— 同步管理页的「立即同步 / 仅上传 / 仅下载」入口。
 *
 * 设计纪律：
 *   1. 本地分布式 KV 始终是**落地缓存与降级底座**：无论选哪个后端，pushProgress 都会先写 KV，
 *      因此只要远端不可用，跨设备续读仍按原有行为工作，不产生回归；
 *   2. 远端同步失败一律静默降级，不阻断翻页与本地保存；
 *   3. 自动同步有 30 秒节流 + 进程内单飞，避免每次自动保存都打网络；
 *   4. 设备列表、最近同步状态落 Preferences，重启可查。
 */
import { common } from '@kit.AbilityKit';
import { AppPrefs } from '../utils/AppPrefs';
import { CrossDeviceProgress, AnnotationSnapshot } from '../utils/CrossDeviceProgress';
import { BookProgress } from '../core/BookProgress';
import { WebDavConfig } from '../backup/BackupManager';
import {
  SyncBackend, SyncConfig, SyncDevice, SyncDirection, SyncOutcome, SyncProgressEntry,
  SyncAnnotationEntry, SyncSnapshot, ConflictPolicy, SYNC_AUTO_THROTTLE_MS, SYNC_MAX_DEVICES,
  emptySnapshot, mergeDevices, normalizeKoSyncUrl,
  shouldAdopt, syncOutcome, syncKeyOf
} from './SyncTypes';
import {
  KoSyncProvider, LocalKvProvider, SyncProvider, WebDavSyncProvider,
  loadDevice, loadKnownDevices, saveKnownDevices
} from './SyncProvider';

export const PREF_SYNC_BACKEND: string = 'sync.backend';
export const PREF_SYNC_AUTO: string = 'sync.auto';
export const PREF_SYNC_POLICY: string = 'sync.policy';
export const PREF_SYNC_KOSYNC_URL: string = 'sync.kosync.baseUrl';
export const PREF_SYNC_KOSYNC_KEY: string = 'sync.kosync.apiKey';
export const PREF_SYNC_LAST_AT: string = 'sync.lastAt';
export const PREF_SYNC_LAST_OK: string = 'sync.lastOk';
export const PREF_SYNC_LAST_MESSAGE: string = 'sync.lastMessage';
/** 本地待同步进度缓存（书名+作者去重，最多 50 本） */
const PREF_SYNC_LOCAL_PROGRESS: string = 'sync.localProgress';
/** 本地待同步划线缓存（最多 20 本） */
const PREF_SYNC_LOCAL_ANNOTATIONS: string = 'sync.localAnnotations';
const MAX_LOCAL_PROGRESS: number = 50;
const MAX_LOCAL_ANNOTATIONS: number = 20;
/** 拉取节流窗口：进书时不阻塞，后台按窗口刷新落地缓存 */
const SYNC_PULL_THROTTLE_MS: number = 60 * 1000;

let syncing: Promise<SyncOutcome> | null = null;
let lastPushAt: number = 0;
let lastPullAt: number = 0;

/** 读同步配置（默认值：本地分布式 KV、不自动、最新优先） */
export async function loadSyncConfig(ctx: common.Context): Promise<SyncConfig> {
  const rawBackend: string = await AppPrefs.getString(ctx, PREF_SYNC_BACKEND, SyncBackend.LOCAL_KV);
  const backend: SyncBackend = rawBackend === SyncBackend.WEBDAV || rawBackend === SyncBackend.KOSYNC
    ? rawBackend as SyncBackend : SyncBackend.LOCAL_KV;
  const rawPolicy: string = await AppPrefs.getString(ctx, PREF_SYNC_POLICY, ConflictPolicy.NEWEST);
  const policy: ConflictPolicy = rawPolicy === ConflictPolicy.LOCAL || rawPolicy === ConflictPolicy.REMOTE
    ? rawPolicy as ConflictPolicy : ConflictPolicy.NEWEST;
  const autoNum: number = await AppPrefs.getNumber(ctx, PREF_SYNC_AUTO, 0);
  const device: SyncDevice = await loadDevice(ctx);
  return {
    backend: backend,
    autoSync: autoNum === 1,
    policy: policy,
    deviceId: device.id,
    deviceName: device.name,
    kosyncBaseUrl: await AppPrefs.getString(ctx, PREF_SYNC_KOSYNC_URL, ''),
    kosyncApiKey: await AppPrefs.getString(ctx, PREF_SYNC_KOSYNC_KEY, '')
  };
}

export async function saveSyncConfig(ctx: common.Context, cfg: SyncConfig): Promise<void> {
  await AppPrefs.setString(ctx, PREF_SYNC_BACKEND, cfg.backend);
  await AppPrefs.setNumber(ctx, PREF_SYNC_AUTO, cfg.autoSync ? 1 : 0);
  await AppPrefs.setString(ctx, PREF_SYNC_POLICY, cfg.policy);
  await AppPrefs.setString(ctx, PREF_SYNC_KOSYNC_URL, normalizeKoSyncUrl(cfg.kosyncBaseUrl));
  await AppPrefs.setString(ctx, PREF_SYNC_KOSYNC_KEY, cfg.kosyncApiKey.trim());
  if (cfg.deviceName.trim().length > 0) {
    const dev: SyncDevice = await loadDevice(ctx);
    dev.name = cfg.deviceName.trim();
    await AppPrefs.setString(ctx, 'sync.deviceName', dev.name);
  }
}

/** 读最近一次同步状态 */
export async function loadSyncStatus(ctx: common.Context): Promise<SyncOutcome> {
  const cfg: SyncConfig = await loadSyncConfig(ctx);
  const at: number = await AppPrefs.getNumber(ctx, PREF_SYNC_LAST_AT, 0);
  const ok: boolean = await AppPrefs.getNumber(ctx, PREF_SYNC_LAST_OK, 0) === 1;
  const message: string = await AppPrefs.getString(ctx, PREF_SYNC_LAST_MESSAGE, '尚未同步');
  const out: SyncOutcome = syncOutcome(ok, cfg.backend, SyncDirection.BOTH, message, 0, 0,
    await loadKnownDevices(ctx));
  out.at = at;
  return out;
}

/** 根据配置构造后端；WebDAV 账密复用备份页已保存配置 */
export async function buildSyncProvider(ctx: common.Context,
  cfg: SyncConfig): Promise<SyncProvider> {
  if (cfg.backend === SyncBackend.WEBDAV) {
    const dav: WebDavConfig = new WebDavConfig();
    dav.baseUrl = await AppPrefs.getString(ctx, 'webdavBaseUrl', '');
    dav.username = await AppPrefs.getString(ctx, 'webdavUsername', '');
    dav.password = await AppPrefs.getString(ctx, 'webdavPassword', '');
    dav.remoteDir = await AppPrefs.getString(ctx, 'webdavBackupRemoteDir', '');
    dav.deviceName = await AppPrefs.getString(ctx, 'webdavBackupDeviceName', '');
    return new WebDavSyncProvider(ctx, dav);
  }
  if (cfg.backend === SyncBackend.KOSYNC) {
    return new KoSyncProvider(ctx, cfg);
  }
  return new LocalKvProvider(ctx);
}

// ─────────────────────────── 本地待同步缓存 ───────────────────────────

function readProgressRows(raw: string): SyncProgressEntry[] {
  if (raw.length === 0) {
    return [];
  }
  try {
    const arr: Array<Record<string, ESObject>> =
      JSON.parse(raw) as Array<Record<string, ESObject>>;
    if (!Array.isArray(arr)) {
      return [];
    }
    const out: SyncProgressEntry[] = [];
    for (let i: number = 0; i < arr.length; i++) {
      const o: Record<string, ESObject> = arr[i];
      if (typeof o.name !== 'string' || (o.name as string).length === 0) {
        continue;
      }
      out.push({
        name: o.name as string,
        author: typeof o.author === 'string' ? o.author as string : '',
        chapterIndex: typeof o.chapterIndex === 'number' ? o.chapterIndex as number : 0,
        chapterPos: typeof o.chapterPos === 'number' ? o.chapterPos as number : 0,
        chapterTime: typeof o.chapterTime === 'number' ? o.chapterTime as number : 0,
        chapterTitle: typeof o.chapterTitle === 'string' ? o.chapterTitle as string : '',
        updatedAt: typeof o.updatedAt === 'number' ? o.updatedAt as number : 0
      });
    }
    return out;
  } catch (e) {
    return [];
  }
}

function readAnnotationRows(raw: string): SyncAnnotationEntry[] {
  if (raw.length === 0) {
    return [];
  }
  try {
    const arr: Array<Record<string, ESObject>> =
      JSON.parse(raw) as Array<Record<string, ESObject>>;
    if (!Array.isArray(arr)) {
      return [];
    }
    const out: SyncAnnotationEntry[] = [];
    for (let i: number = 0; i < arr.length; i++) {
      const o: Record<string, ESObject> = arr[i];
      if (typeof o.name !== 'string' || (o.name as string).length === 0
        || typeof o.json !== 'string') {
        continue;
      }
      out.push({
        name: o.name as string,
        author: typeof o.author === 'string' ? o.author as string : '',
        json: o.json as string,
        updatedAt: typeof o.updatedAt === 'number' ? o.updatedAt as number : 0
      });
    }
    return out;
  } catch (e) {
    return [];
  }
}

/** 按书名+作者 upsert 进度缓存，按更新时间倒序保留前 N 本 */
async function recordProgress(ctx: common.Context, entry: SyncProgressEntry): Promise<void> {
  const rows: SyncProgressEntry[] = readProgressRows(
    await AppPrefs.getString(ctx, PREF_SYNC_LOCAL_PROGRESS, '[]'));
  const key: string = syncKeyOf(entry.name, entry.author);
  let replaced: boolean = false;
  for (let i: number = 0; i < rows.length; i++) {
    if (syncKeyOf(rows[i].name, rows[i].author) === key) {
      if (entry.updatedAt >= rows[i].updatedAt) {
        rows[i] = entry;
      }
      replaced = true;
      break;
    }
  }
  if (!replaced) {
    rows.push(entry);
  }
  rows.sort((a: SyncProgressEntry, b: SyncProgressEntry): number => b.updatedAt - a.updatedAt);
  const trimmed: SyncProgressEntry[] = rows.length > MAX_LOCAL_PROGRESS
    ? rows.slice(0, MAX_LOCAL_PROGRESS) : rows;
  await AppPrefs.setString(ctx, PREF_SYNC_LOCAL_PROGRESS, JSON.stringify(trimmed));
}

/** 按书名+作者 upsert 划线缓存；容量超限时优先淘汰最旧项 */
async function recordAnnotations(ctx: common.Context, entry: SyncAnnotationEntry): Promise<void> {
  const rows: SyncAnnotationEntry[] = readAnnotationRows(
    await AppPrefs.getString(ctx, PREF_SYNC_LOCAL_ANNOTATIONS, '[]'));
  const key: string = syncKeyOf(entry.name, entry.author);
  let replaced: boolean = false;
  for (let i: number = 0; i < rows.length; i++) {
    if (syncKeyOf(rows[i].name, rows[i].author) === key) {
      if (entry.updatedAt >= rows[i].updatedAt) {
        rows[i] = entry;
      }
      replaced = true;
      break;
    }
  }
  if (!replaced) {
    rows.push(entry);
  }
  rows.sort((a: SyncAnnotationEntry, b: SyncAnnotationEntry): number => b.updatedAt - a.updatedAt);
  let trimmed: SyncAnnotationEntry[] = rows.length > MAX_LOCAL_ANNOTATIONS
    ? rows.slice(0, MAX_LOCAL_ANNOTATIONS) : rows;
  while (trimmed.length > 1 && JSON.stringify(trimmed).length > 512 * 1024) {
    trimmed = trimmed.slice(0, trimmed.length - 1);
  }
  await AppPrefs.setString(ctx, PREF_SYNC_LOCAL_ANNOTATIONS, JSON.stringify(trimmed));
}

/** 汇总本地快照（供上传） */
export async function collectLocalSnapshot(ctx: common.Context): Promise<SyncSnapshot> {
  const device: SyncDevice = await loadDevice(ctx);
  const snap: SyncSnapshot = emptySnapshot(device);
  snap.progress = readProgressRows(await AppPrefs.getString(ctx, PREF_SYNC_LOCAL_PROGRESS, '[]'));
  snap.annotations = readAnnotationRows(
    await AppPrefs.getString(ctx, PREF_SYNC_LOCAL_ANNOTATIONS, '[]'));
  snap.devices = mergeDevices(await loadKnownDevices(ctx), [device]);
  return snap;
}

/** 把远端快照落回本地 KV（落地缓存），供阅读页/划线页按既有机制读取 */
async function applyRemoteSnapshot(ctx: common.Context, snap: SyncSnapshot,
  policy: ConflictPolicy): Promise<number> {
  let count: number = 0;
  for (let i: number = 0; i < snap.progress.length; i++) {
    const e: SyncProgressEntry = snap.progress[i];
    const localRows: SyncProgressEntry[] = readProgressRows(
      await AppPrefs.getString(ctx, PREF_SYNC_LOCAL_PROGRESS, '[]'));
    let localTime: number = 0;
    for (let j: number = 0; j < localRows.length; j++) {
      if (syncKeyOf(localRows[j].name, localRows[j].author) === syncKeyOf(e.name, e.author)) {
        localTime = localRows[j].updatedAt;
        break;
      }
    }
    if (!shouldAdopt(localTime, e.updatedAt, policy)) {
      continue;
    }
    const p: BookProgress = BookProgress.of(e.name, e.author, e.chapterIndex, e.chapterPos,
      e.updatedAt, e.chapterTitle);
    await CrossDeviceProgress.write(ctx, p);
    await recordProgress(ctx, e);
    count++;
  }
  for (let i: number = 0; i < snap.annotations.length; i++) {
    const a: SyncAnnotationEntry = snap.annotations[i];
    const localRows: SyncAnnotationEntry[] = readAnnotationRows(
      await AppPrefs.getString(ctx, PREF_SYNC_LOCAL_ANNOTATIONS, '[]'));
    let localTime: number = 0;
    for (let j: number = 0; j < localRows.length; j++) {
      if (syncKeyOf(localRows[j].name, localRows[j].author) === syncKeyOf(a.name, a.author)) {
        localTime = localRows[j].updatedAt;
        break;
      }
    }
    if (!shouldAdopt(localTime, a.updatedAt, policy)) {
      continue;
    }
    await CrossDeviceProgress.writeAnnotations(ctx, a.name, a.author, a.json, a.updatedAt);
    await recordAnnotations(ctx, a);
    count++;
  }
  const devices: SyncDevice[] = mergeDevices(await loadKnownDevices(ctx), snap.devices);
  await saveKnownDevices(ctx, devices);
  return count;
}

// ─────────────────────────── 对外主入口 ───────────────────────────

/**
 * 执行一次同步。单飞锁保证并发调用排队，不并发写同一远端快照。
 * auto=true 时受 30 秒节流约束；手动点击忽略节流。
 */
export function sync(ctx: common.Context, direction: SyncDirection,
  auto: boolean = false): Promise<SyncOutcome> {
  if (syncing !== null) {
    return syncing;
  }
  syncing = syncInner(ctx, direction, auto).finally((): void => {
    syncing = null;
  });
  return syncing;
}

async function syncInner(ctx: common.Context, direction: SyncDirection,
  auto: boolean): Promise<SyncOutcome> {
  const cfg: SyncConfig = await loadSyncConfig(ctx);
  const now: number = Date.now();
  if (auto && now - lastPushAt < SYNC_AUTO_THROTTLE_MS) {
    return syncOutcome(true, cfg.backend, direction, '自动同步处于节流窗口', 0, 0,
      await loadKnownDevices(ctx));
  }
  if (cfg.backend === SyncBackend.LOCAL_KV) {
    const snap: SyncSnapshot = await collectLocalSnapshot(ctx);
    const provider: LocalKvProvider = new LocalKvProvider(ctx);
    const out: SyncOutcome = await provider.push(snap, cfg.policy);
    await saveKnownDevices(ctx, mergeDevices(await loadKnownDevices(ctx), snap.devices));
    await writeSyncStatus(ctx, out);
    return out;
  }
  try {
    const provider: SyncProvider = await buildSyncProvider(ctx, cfg);
    let pushed: number = 0;
    let pulled: number = 0;
    let ok: boolean = true;
    let message: string = '';
    if (direction === SyncDirection.PULL || direction === SyncDirection.BOTH) {
      const remote: SyncSnapshot | null = await provider.pull();
      if (remote !== null) {
        pulled = await applyRemoteSnapshot(ctx, remote, cfg.policy);
        message = pulled > 0 ? `已采用 ${pulled} 项远端数据` : '远端无更新';
      } else if (cfg.backend === SyncBackend.KOSYNC) {
        message = 'KOSync 按书逐本同步，打开书籍时采用远端进度';
      } else {
        message = '远端暂无快照';
      }
      lastPullAt = now;
    }
    if (direction === SyncDirection.PUSH || direction === SyncDirection.BOTH) {
      const snap: SyncSnapshot = await collectLocalSnapshot(ctx);
      if (cfg.backend === SyncBackend.KOSYNC) {
        // KOSync 以章节数为百分比分母，存在 device.lastChapter 作为提示
        if (snap.progress.length > 0) {
          snap.device.lastChapter = Math.max(1, snap.progress[0].chapterIndex + 1);
        }
      }
      const out: SyncOutcome = await provider.push(snap, cfg.policy);
      pushed = out.pushed;
      if (!out.ok) {
        ok = false;
        message = message.length > 0 ? `${message}；${out.message}` : out.message;
      } else if (message.length === 0) {
        message = out.message;
      }
      out.pushed = pushed;
      out.pulled = pulled;
      out.ok = ok;
      out.message = message;
      await writeSyncStatus(ctx, out);
      lastPushAt = now;
      return out;
    }
    const out: SyncOutcome = syncOutcome(true, cfg.backend, direction, message,
      pushed, pulled, await provider.listDevices());
    await writeSyncStatus(ctx, out);
    lastPullAt = now;
    return out;
  } catch (e) {
    const err: Error = e as Error;
    const out: SyncOutcome = syncOutcome(false, cfg.backend, direction,
      `同步异常：${err.message}`, 0, 0, await loadKnownDevices(ctx));
    await writeSyncStatus(ctx, out);
    return out;
  }
}

async function writeSyncStatus(ctx: common.Context, out: SyncOutcome): Promise<void> {
  await AppPrefs.setNumber(ctx, PREF_SYNC_LAST_AT, out.at);
  await AppPrefs.setNumber(ctx, PREF_SYNC_LAST_OK, out.ok ? 1 : 0);
  await AppPrefs.setString(ctx, PREF_SYNC_LAST_MESSAGE, out.message);
}

/** 后端连通性检查（同步管理页「测试连接」） */
export async function testSyncConnection(ctx: common.Context): Promise<boolean> {
  const cfg: SyncConfig = await loadSyncConfig(ctx);
  try {
    const provider: SyncProvider = await buildSyncProvider(ctx, cfg);
    return await provider.check();
  } catch (e) {
    return false;
  }
}

/** 设备清单（本机置顶 + 远端/缓存合并） */
export async function listSyncDevices(ctx: common.Context): Promise<SyncDevice[]> {
  const cfg: SyncConfig = await loadSyncConfig(ctx);
  const device: SyncDevice = await loadDevice(ctx);
  let remote: SyncDevice[] = [device];
  try {
    const provider: SyncProvider = await buildSyncProvider(ctx, cfg);
    remote = mergeDevices(remote, await provider.listDevices());
  } catch (e) {
    remote = mergeDevices(remote, await loadKnownDevices(ctx));
  }
  await saveKnownDevices(ctx, remote);
  return remote;
}

// ─────────────────────────── 阅读主链接入 ───────────────────────────

/** 写进度：必写本地 KV，按配置节流触发远端同步 */
export async function pushProgress(ctx: common.Context, p: BookProgress): Promise<void> {
  await CrossDeviceProgress.write(ctx, p);
  await recordProgress(ctx, {
    name: p.name, author: p.author, chapterIndex: p.durChapterIndex,
    chapterPos: p.durChapterPos, chapterTime: p.durChapterTime,
    chapterTitle: p.durChapterTitle, updatedAt: Date.now()
  });
  const cfg: SyncConfig = await loadSyncConfig(ctx);
  if (cfg.autoSync && cfg.backend !== SyncBackend.LOCAL_KV) {
    sync(ctx, SyncDirection.PUSH, true).catch((): void => {});
  }
}

/** 读进度：先读本地落地缓存，KOSync 后端额外按百分比拉取一次 */
export async function pullProgress(ctx: common.Context, name: string,
  author: string): Promise<BookProgress | null> {
  const local: BookProgress | null = await CrossDeviceProgress.read(ctx, name, author);
  const cfg: SyncConfig = await loadSyncConfig(ctx);
  if (cfg.backend === SyncBackend.KOSYNC) {
    const provider: KoSyncProvider = new KoSyncProvider(ctx, cfg);
    const remote = await provider.readProgress(name, author);
    if (remote !== null && remote.timestamp > 0) {
      const rows: SyncProgressEntry[] = readProgressRows(
        await AppPrefs.getString(ctx, PREF_SYNC_LOCAL_PROGRESS, '[]'));
      let chapterCount: number = 1;
      for (let i: number = 0; i < rows.length; i++) {
        if (syncKeyOf(rows[i].name, rows[i].author) === syncKeyOf(name, author)) {
          chapterCount = Math.max(1, rows[i].chapterIndex + 1);
          break;
        }
      }
      const entry: SyncProgressEntry = {
        name: name, author: author, chapterIndex: 0, chapterPos: 0,
        chapterTime: 0, chapterTitle: '', updatedAt: remote.timestamp
      };
      const converted: BookProgress = KoSyncProvider.toProgress(entry,
        remote.percentage, chapterCount, remote.timestamp);
      if (local === null || shouldAdopt(local.durChapterTime, remote.timestamp, cfg.policy)) {
        return converted;
      }
    }
    return local;
  }
  if (cfg.backend === SyncBackend.WEBDAV && Date.now() - lastPullAt > SYNC_PULL_THROTTLE_MS) {
    // 后台刷新落地缓存，本次不阻塞阅读；下次进书即可采用
    sync(ctx, SyncDirection.PULL, true).catch((): void => {});
  }
  return local;
}

/** 冲突判定委托给纯函数（供 ReaderPage 复用，口径一致） */
export async function shouldAdoptProgress(ctx: common.Context, localTime: number,
  remoteTime: number): Promise<boolean> {
  const cfg: SyncConfig = await loadSyncConfig(ctx);
  return shouldAdopt(localTime, remoteTime, cfg.policy);
}

/** 写划线快照 */
export async function pushAnnotations(ctx: common.Context, name: string, author: string,
  json: string, updatedAt: number): Promise<void> {
  await CrossDeviceProgress.writeAnnotations(ctx, name, author, json, updatedAt);
  await recordAnnotations(ctx, { name: name, author: author, json: json, updatedAt: updatedAt });
  const cfg: SyncConfig = await loadSyncConfig(ctx);
  if (cfg.autoSync && cfg.backend === SyncBackend.WEBDAV) {
    sync(ctx, SyncDirection.PUSH, true).catch((): void => {});
  }
}

/** 读划线快照（WebDAV 后端在节流窗口内后台刷新缓存） */
export async function pullAnnotations(ctx: common.Context, name: string,
  author: string): Promise<AnnotationSnapshot | null> {
  const cfg: SyncConfig = await loadSyncConfig(ctx);
  if (cfg.backend === SyncBackend.WEBDAV && Date.now() - lastPullAt > SYNC_PULL_THROTTLE_MS) {
    sync(ctx, SyncDirection.PULL, true).catch((): void => {});
  }
  return CrossDeviceProgress.readAnnotations(ctx, name, author);
}
