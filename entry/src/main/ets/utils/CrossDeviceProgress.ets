/**
 * 跨设备续读：用分布式 KV 同步「读到哪了」。
 *
 * 为什么不用 continuationManager（Ability 流转）：
 *   续读是「手机上读，平板上打开同一本接着读」，不是把整个页面迁移过去。
 *   流转要用户主动发起、且要序列化整页状态；KV 只同步一个进度快照，
 *   没有设备时也能当普通本地存储用，失败时静默降级，不影响阅读。
 *
 * 身份口径沿用 core/BookProgress 的注释：书名 + 作者（跨源不变，不是数据库主键）。
 * key 用 FNV-1a 32 位（非加密，只做键），value 里仍带 name/author，读出时校验，
 * 避免 hash 撞键把另一本书的进度套到当前书上。
 */
import { distributedKVStore } from '@kit.ArkData';
import { common, abilityAccessCtrl, Permissions } from '@kit.AbilityKit';
import { BookProgress } from '../core/BookProgress';

const SYNC_PERMISSION: Permissions = 'ohos.permission.DISTRIBUTED_DATASYNC' as Permissions;

const STORE_ID: string = 'legadoCrossRead';
const KEY_PREFIX: string = 'p:';
/** 划线/笔记快照的键前缀（与进度快照分开，互不覆盖） */
const ANNOTATION_PREFIX: string = 'a:';
const FNV_OFFSET: number = 2166136261;
const FNV_PRIME: number = 16777619;

/** 划线快照载荷（ArkTS 要求对象字面量必须有显式类型） */
export interface AnnotationSnapshot {
  name: string;
  author: string;
  updatedAt: number;
  json: string;
}

export class CrossDeviceProgress {
  private static manager: distributedKVStore.KVManager | null = null;
  private static store: distributedKVStore.SingleKVStore | null = null;
  /** 一次性失败：无权限/设备不支持时不再反复重试，避免每次翻页都抛异常 */
  private static unavailable: boolean = false;

  /** 稳定键：FNV-1a 32 位。value 里带 name/author 兜底校验 */
  static keyOf(name: string, author: string): string {
    const raw: string = name + '\u0000' + author;
    let h: number = FNV_OFFSET;
    for (let i = 0; i < raw.length; i++) {
      h ^= raw.charCodeAt(i);
      h = Math.imul(h, FNV_PRIME);
    }
    return KEY_PREFIX + (h >>> 0).toString(36);
  }

  /** 划线快照键：与进度键同 hash 口径，只换前缀 */
  static annotationKeyOf(name: string, author: string): string {
    const raw: string = name + '\u0000' + author;
    let h: number = FNV_OFFSET;
    for (let i = 0; i < raw.length; i++) {
      h ^= raw.charCodeAt(i);
      h = Math.imul(h, FNV_PRIME);
    }
    return ANNOTATION_PREFIX + (h >>> 0).toString(36);
  }

  /**
   * 远端进度是否比本地新。1 秒容差：两端几乎同时各写一次时，
   * 不因为几毫秒差就把刚翻的页拽回去。
   */
  static shouldAdopt(localTime: number, remoteTime: number): boolean {
    // 本地从未读过（时间 0）时不能被 1 秒容差挡住，否则新设备永远拿不到进度
    if (localTime <= 0) {
      return remoteTime > 0;
    }
    return remoteTime > localTime + 1000;
  }

  /** 初始化分布式 KV；失败返回 false，调用方静默降级 */
  static async init(ctx: common.Context): Promise<boolean> {
    if (CrossDeviceProgress.store !== null) {
      return true;
    }
    if (CrossDeviceProgress.unavailable) {
      return false;
    }
    try {
      // DISTRIBUTED_DATASYNC 是 user_grant：不弹窗申请，KV 会被系统拒绝。
      // 申请只在 init 成功前做一次，结果随 store/unavailable 缓存。
      const atManager = abilityAccessCtrl.createAtManager();
      const result = await atManager.requestPermissionsFromUser(ctx, [SYNC_PERMISSION]);
      if (result.authResults.length === 0 || result.authResults[0] !== 0) {
        CrossDeviceProgress.unavailable = true;
        return false;
      }
      const config: distributedKVStore.KVManagerConfig = {
        context: ctx,
        bundleName: 'com.wyf.legado',
      };
      CrossDeviceProgress.manager = distributedKVStore.createKVManager(config);
      const options: distributedKVStore.Options = {
        createIfMissing: true,
        encrypt: false,
        backup: false,
        autoSync: true,
        securityLevel: distributedKVStore.SecurityLevel.S1,
      };
      CrossDeviceProgress.store = await CrossDeviceProgress.manager.getKVStore<distributedKVStore.SingleKVStore>(
        STORE_ID, options);
      return CrossDeviceProgress.store !== null;
    } catch (raw) {
      CrossDeviceProgress.unavailable = true;
      return false;
    }
  }

  /** 写入进度快照；任何失败都吞掉 —— 跨设备是增强，不是阅读的前置条件 */
  static async write(ctx: common.Context, p: BookProgress): Promise<void> {
    if (!await CrossDeviceProgress.init(ctx)) {
      return;
    }
    try {
      const store: distributedKVStore.SingleKVStore | null = CrossDeviceProgress.store;
      if (store === null) {
        return;
      }
      await store.put(CrossDeviceProgress.keyOf(p.name, p.author), JSON.stringify(p));
    } catch (raw) {
      // 单设备/未组网时 put 可能失败，不影响本地进度
      return;
    }
  }

  /** 读另一台设备写下的进度；键撞车或解析失败一律当没有 */
  static async read(ctx: common.Context, name: string, author: string): Promise<BookProgress | null> {
    if (!await CrossDeviceProgress.init(ctx)) {
      return null;
    }
    try {
      const store: distributedKVStore.SingleKVStore | null = CrossDeviceProgress.store;
      if (store === null) {
        return null;
      }
      const value: boolean | string | number | Uint8Array =
        await store.get(CrossDeviceProgress.keyOf(name, author));
      if (typeof value !== 'string' || value.length === 0) {
        return null;
      }
      const obj = JSON.parse(value) as Record<string, ESObject>;
      const p: BookProgress = BookProgress.of(
        typeof obj.name === 'string' ? obj.name as string : '',
        typeof obj.author === 'string' ? obj.author as string : '',
        typeof obj.durChapterIndex === 'number' ? obj.durChapterIndex as number : 0,
        typeof obj.durChapterPos === 'number' ? obj.durChapterPos as number : 0,
        typeof obj.durChapterTime === 'number' ? obj.durChapterTime as number : 0,
        typeof obj.durChapterTitle === 'string' ? obj.durChapterTitle as string : '',
      );
      // hash 撞键兜底：不是这本书的快照一律不采用
      if (!p.isSameBook(name, author)) {
        return null;
      }
      return p;
    } catch (raw) {
      return null;
    }
  }

  /** 写划线/笔记快照（json 为 MarkingViewModel.exportJson() 的结果） */
  static async writeAnnotations(ctx: common.Context, name: string, author: string,
    json: string, updatedAt: number): Promise<void> {
    if (!await CrossDeviceProgress.init(ctx)) {
      return;
    }
    try {
      const store: distributedKVStore.SingleKVStore | null = CrossDeviceProgress.store;
      if (store === null) {
        return;
      }
      const snap: AnnotationSnapshot = {
        name: name, author: author, updatedAt: updatedAt, json: json,
      };
      await store.put(CrossDeviceProgress.annotationKeyOf(name, author), JSON.stringify(snap));
    } catch (raw) {
      return;
    }
  }

  /** 读划线快照；撞键或格式不对一律当没有 */
  static async readAnnotations(ctx: common.Context, name: string, author: string): Promise<AnnotationSnapshot | null> {
    if (!await CrossDeviceProgress.init(ctx)) {
      return null;
    }
    try {
      const store: distributedKVStore.SingleKVStore | null = CrossDeviceProgress.store;
      if (store === null) {
        return null;
      }
      const value: boolean | string | number | Uint8Array =
        await store.get(CrossDeviceProgress.annotationKeyOf(name, author));
      if (typeof value !== 'string' || value.length === 0) {
        return null;
      }
      const obj = JSON.parse(value) as Record<string, ESObject>;
      const remoteName: string = typeof obj.name === 'string' ? obj.name as string : '';
      const remoteAuthor: string = typeof obj.author === 'string' ? obj.author as string : '';
      const json: string = typeof obj.json === 'string' ? obj.json as string : '';
      const updatedAt: number = typeof obj.updatedAt === 'number' ? obj.updatedAt as number : 0;
      // hash 撞键兜底：不是这本书的快照不采用
      if (remoteName !== name || remoteAuthor !== author || json.length === 0) {
        return null;
      }
      const snap: AnnotationSnapshot = {
        name: remoteName, author: remoteAuthor, updatedAt: updatedAt, json: json,
      };
      return snap;
    } catch (raw) {
      return null;
    }
  }
}
