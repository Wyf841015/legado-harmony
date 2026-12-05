/**
 * 自动备份服务 —— 移植自 upstream legado Backup.kt 的 autoBack() 策略。
 *
 * 上游设计（见 /vol2/1000/legado-ref help/storage/Backup.kt）：
 *   · 不做后台定时器，而在「应用退出 / 退出阅读页」等生命周期点机会触发
 *   · shouldBackup(): lastBackup + 24h < now，双检锁防并发
 *   · 远端已有当天备份则只更新时间戳，不重复上传
 *
 * 本模块只做纯逻辑 + WebDAV 上传，不持有 UI 状态（不复用 BackupViewModel.webDavBackup，
 * 那个方法带 busy/toast 状态，后台调用会污染页面）。
 */
import { common } from '@kit.AbilityKit';
import { AppPrefs, PREF_LAST_BACKUP_AT } from '../utils/AppPrefs';
import { BackupManager, BackupSnapshot, WebDavClient, WebDavConfig, WebDavResult } from '../backup/BackupManager';
import { DefaultBackupDataPort } from '../viewmodel/BackupViewModel';

/** 自动备份总开关（默认关，用户显式打开才生效） */
export const PREF_AUTO_BACKUP_ON: string = 'autoBackupOn';
/** 退出 App 时自动备份（默认开） */
export const PREF_AUTO_ON_EXIT: string = 'autoBackupOnExit';
/** 退出阅读页时自动备份（默认开） */
export const PREF_AUTO_ON_READ_EXIT: string = 'autoBackupOnReadExit';
/** 备份间隔（毫秒，默认 24 小时；0 表示每次触发都备份） */
export const PREF_AUTO_INTERVAL_MS: string = 'autoBackupIntervalMs';
export const DEFAULT_AUTO_INTERVAL_MS: number = 24 * 60 * 60 * 1000;

/** 触发来源（仅用于日志，不影响策略） */
export enum AutoBackupTrigger {
  APP_EXIT = 'appExit',
  READ_EXIT = 'readExit',
  MANUAL = 'manual',
}

/** 运行结果 */
export class AutoBackupOutcome {
  ran: boolean = false;
  success: boolean = false;
  message: string = '';
}

/** 串行锁：同进程内多个触发点排队，不并发上传 */
let running: Promise<AutoBackupOutcome> | null = null;

export class AutoBackupService {
  /** 读开关（preferences 只支持 number/string，用 1/0 表示布尔） */
  static async isOn(ctx: common.Context, key: string, def: boolean): Promise<boolean> {
    const v: number = await AppPrefs.getNumber(ctx, key, def ? 1 : 0);
    return v === 1;
  }

  static async setOn(ctx: common.Context, key: string, value: boolean): Promise<void> {
    await AppPrefs.setNumber(ctx, key, value ? 1 : 0);
  }

  /** 距上次备份是否已达间隔 */
  static async shouldBackup(ctx: common.Context, nowMs: number): Promise<boolean> {
    const interval: number = await AppPrefs.getNumber(ctx, PREF_AUTO_INTERVAL_MS, DEFAULT_AUTO_INTERVAL_MS);
    // 与手动备份 markBackedUp / 首页 HomeViewModel 同口径：时间戳以字符串落盘。
    // 用 getNumber 读字符串会拿到默认值 0，导致每次都误判「从未备份」。
    const rawLast: string = await AppPrefs.getString(ctx, PREF_LAST_BACKUP_AT, '');
    const parsedLast: number = rawLast.length > 0 ? Number(rawLast) : 0;
    const last: number = Number.isFinite(parsedLast) ? parsedLast : 0;
    if (interval <= 0) {
      return true;
    }
    return last + interval <= nowMs;
  }

  /** 统一入口：粗判开关 → 串行锁 → 锁内再判 → 上传 */
  static run(ctx: common.Context, trigger: AutoBackupTrigger): Promise<AutoBackupOutcome> {
    if (running !== null) {
      return running;
    }
    running = AutoBackupService.runInner(ctx, trigger).finally((): void => {
      running = null;
    });
    return running;
  }

  private static async runInner(ctx: common.Context, trigger: AutoBackupTrigger): Promise<AutoBackupOutcome> {
    const out: AutoBackupOutcome = new AutoBackupOutcome();
    try {
      // 总开关
      if (!(await AutoBackupService.isOn(ctx, PREF_AUTO_BACKUP_ON, false))) {
        out.message = '自动备份未开启';
        return out;
      }
      // 分触发点开关
      if (trigger === AutoBackupTrigger.APP_EXIT &&
          !(await AutoBackupService.isOn(ctx, PREF_AUTO_ON_EXIT, true))) {
        out.message = '退出时自动备份未开启';
        return out;
      }
      if (trigger === AutoBackupTrigger.READ_EXIT &&
          !(await AutoBackupService.isOn(ctx, PREF_AUTO_ON_READ_EXIT, true))) {
        out.message = '退出阅读页时自动备份未开启';
        return out;
      }
      // 双检：进锁后再判一次（上游同款）
      const nowMs: number = Date.now();
      if (!(await AutoBackupService.shouldBackup(ctx, nowMs))) {
        out.message = '距上次备份未满间隔';
        return out;
      }
      // WebDAV 配置：四项缺一不可（与 BackupViewModel.webDavFormError 同口径）
      const url: string = await AppPrefs.getString(ctx, 'webdavBaseUrl', '');
      const user: string = await AppPrefs.getString(ctx, 'webdavUsername', '');
      const password: string = await AppPrefs.getString(ctx, 'webdavPassword', '');
      const remoteDir: string = await AppPrefs.getString(ctx, 'webdavBackupRemoteDir', '');
      const deviceName: string = await AppPrefs.getString(ctx, 'webdavBackupDeviceName', '');
      if (url.length === 0 || user.length === 0 || password.length === 0) {
        out.message = 'WebDAV 未配置完整';
        return out;
      }
      const cfg: WebDavConfig = AutoBackupService.buildConfig(url, user, password, remoteDir, deviceName);
      const client: WebDavClient = new WebDavClient(cfg);
      const check: WebDavResult = await client.check();
      if (!check.ok) {
        out.message = 'WebDAV 连接失败：' + check.message;
        return out;
      }
      // 当天备份已存在则只更新时间戳（上游 hasBackUp 策略，用 listBackups 判断）
      const name: string = BackupManager.defaultFileName(nowMs, cfg.safeDeviceName());
      const existing: string[] = await client.listBackups().then(
        (entries): string[] => entries.map((e): string => e.name));
      out.ran = true;
      if (existing.includes(name)) {
        await AppPrefs.setString(ctx, PREF_LAST_BACKUP_AT, `${nowMs}`);
        out.success = true;
        out.message = '当天已有备份，跳过上传';
        return out;
      }
      // 收集快照（复用与手动备份相同的数据端口）
      const port: DefaultBackupDataPort = new DefaultBackupDataPort(ctx);
      const snap: BackupSnapshot = await port.collect();
      const result: WebDavResult = await client.uploadSnapshot(name, snap, false);
      if (!result.ok) {
        out.message = '上传失败：' + result.message;
        return out;
      }
      await AppPrefs.setString(ctx, PREF_LAST_BACKUP_AT, `${nowMs}`);
      out.success = true;
      out.message = '已自动备份：' + name;
    } catch (raw) {
      out.message = '自动备份异常：' + String(raw);
    }
    return out;
  }

  private static buildConfig(url: string, user: string, password: string,
    dir: string, device: string): WebDavConfig {
    const cfg: WebDavConfig = new WebDavConfig();
    cfg.baseUrl = url.trim();
    cfg.username = user.trim();
    cfg.password = password;
    cfg.remoteDir = dir.trim().length > 0 ? dir.trim() : cfg.remoteDir;
    cfg.deviceName = device.trim();
    return cfg;
  }
}
