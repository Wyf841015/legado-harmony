/**
 * 备份恢复页 ViewModel —— 一切会算错的逻辑都在这里。
 *
 * 迁移自 legado: help/Backup.kt + help/storage/Restore.kt + ui/backup/BackupViewModel.kt
 * （GPL-3.0）。服务层 backup/BackupManager.ets 已有快照/序列化/解析/恢复落库实现；
 * 本层做「UI 状态 + 文件名/时间戳 + 预览校验 + 恢复汇总聚合」。
 *
 * 端口注入：BackupDataPort（DAO 读写）+ BackupFilePort（本地文件），测试用 Fake 跑真逻辑。
 *
 * 范围约定：
 *   · WebDAV：配置/传输已有实现，本页负责本地备份/恢复与 WebDAV 面板；
 *   · 分组恢复：BookGroupDao.upsertAll 写回完整字段（内置负值分组不落表）。
 */

import { WebDavClient, WebDavConfig, WebDavEntry, WebDavResult } from '../backup/BackupManager';
import { AppPrefs, PREF_LAST_BACKUP_AT } from '../utils/AppPrefs';

import { BackupManager, BackupSnapshot, BackupParseResult, BACKUP_VERSION, BackupSetting } from '../backup/BackupManager';
import { buildLegadoZipFiles, parseLegadoZipFiles, LegadoZipFile } from '../backup/LegadoZipCompat';
import { BookSourceMergeMode, BookSourceMergeResult } from '../backup/BookSourceIO';
import { DbProvider } from '../data/db/DbProvider';
import { BookSourceDao } from '../data/dao/BookSourceDao';
import { BookGroupDao } from '../data/dao/BookGroupDao';
import { BookGroup } from '../core/BookGroup';
import { BookDao } from '../data/dao/BookDao';
import { ReplaceRuleDao } from '../data/dao/ReplaceRuleDao';
import { BookmarkDao } from '../data/dao/BookmarkDao';
import { ReadRecordDao } from '../data/dao/ReadRecordDao';
import { RssSourceDao } from '../data/dao/RssSourceDao';
import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

/**
 * WebDAV 配置的持久化键。
 *
 * baseUrl / username 与 RemoteBookPage **共用同一组键**：同一台 WebDAV 服务器在
 * 「远程书籍」和「备份与恢复」里是同一个账号，各存一份只会让用户填两遍。
 * （RemoteBookPage 的注释本来就写着「连接信息沿用备份页保存的值」，
 *  但备份页此前从未保存过，所以两边一直都没预填。）
 *
 * 远端目录必须分开存：备份目录（默认 backup）与书籍目录语义不同，
 * 共用会让远程书籍页跑进备份目录里去。
 *
 * **密码也落盘**（用户明确要求：不想每次填）。处理方式与云 TTS 的
 * apiKey / secretKey 保持一致 —— 存在应用私有 preferences 里、界面用
 * InputType.Password 打码、不写日志、不导出：
 *   · preferences 在应用沙箱内，读取需要应用自身身份
 *   · 没有另做 AES：Crypto 只有加解密原语、没有密钥管理，硬编码密钥会进仓库，
 *     属于「看起来安全实际更糟」，不如沿用项目既有的明文落盘 + 界面打码口径
 * 注意这条键只给备份页用；RemoteBookPage 故意不读它（那里仍是每次手输）。
 */
const PREF_WD_BASE_URL: string = 'webdavBaseUrl';
const PREF_WD_USERNAME: string = 'webdavUsername';
const PREF_WD_PASSWORD: string = 'webdavPassword';
const PREF_WD_BACKUP_REMOTE_DIR: string = 'webdavBackupRemoteDir';
const PREF_WD_BACKUP_DEVICE_NAME: string = 'webdavBackupDeviceName';

/**
 * 进备份的应用设置项。
 *
 * 为什么要 `numeric` 标记：preferences 的 getNumber / getString 是两套 API，
 * 用错类型读不到值只会静默返回默认值 —— 表现为「备份里有这一项，恢复后没生效」。
 * 所以每一项都显式声明它当初是按数字还是按字符串存的。
 */
export class BackupSettingDef {
  key: string = '';
  numeric: boolean = true;

  constructor(key: string, numeric: boolean) {
    this.key = key;
    this.numeric = numeric;
  }
}

/** 当前会进备份的设置项（新增设置时记得在这里登记，否则备份里没有它） */
export const BACKUP_SETTING_DEFS: BackupSettingDef[] = [
  new BackupSettingDef('readingGoalMinutes', true),
  new BackupSettingDef('readerPageFlipMode', true),
  new BackupSettingDef('eyeProtectionOn', true),
  new BackupSettingDef('eyeProtectionIntensity', true),
  new BackupSettingDef('eyeProtectionAutoNight', true),
  new BackupSettingDef('eyeProtectionSchedule', true),
  new BackupSettingDef('eyeProtectionStart', false),
  new BackupSettingDef('eyeProtectionEnd', false),
  new BackupSettingDef('showBottomNav', true),
  new BackupSettingDef('bottomNavOpacity', true),
  new BackupSettingDef('setting.other.showBookIntro.b', true),
];

/** 数据端口：备份采集 + 恢复落库（默认实现委托 BackupManager + 真实 DAO） */
/**
 * 数组长度（容错）。
 * 进度文案里想写「正在恢复书签（128 条）」，但备份文件/快照来自各种版本，
 * 个别键可能是 undefined 或不是数组 —— 计数这种纯展示的事绝不能把恢复搞挂。
 */
function countOf(value: ESObject): number {
  if (Array.isArray(value)) {
    return (value as ESObject[]).length;
  }
  return 0;
}

/**
 * 进度回调：页面注入，用来把「现在在做什么」显示出来。
 * 备份/恢复里最慢的是网络与逐表写库，没有反馈时用户只能干等，还以为卡死了。
 */
export type BackupProgress = (step: string) => void;

export interface BackupDataPort {
  collect(): Promise<BackupSnapshot>;
  restoreSources(snap: BackupSnapshot, mode: BookSourceMergeMode): Promise<BookSourceMergeResult>;
  restoreBooks(snap: BackupSnapshot): Promise<number>;
  restoreRules(snap: BackupSnapshot): Promise<number>;
  restoreGroups(snap: BackupSnapshot): Promise<number>;
  /* ── v2：书签 / 阅读记录三表 / RSS / 设置 ── */
  restoreBookmarks(snap: BackupSnapshot): Promise<number>;
  restoreReadRecords(snap: BackupSnapshot): Promise<number>;
  restoreRssSources(snap: BackupSnapshot): Promise<number>;
  restoreSettings(snap: BackupSnapshot): Promise<number>;
}

/** buildBackupText 的返回：文件名 + 文本内容（失败时 text 为空、error 有值） */
export class BackupTextResult {
  ok: boolean = false;
  name: string = '';
  text: string = '';
  error: string = '';
}

export class LegadoZipBuildResult {
  ok: boolean = false;
  name: string = '';
  files: LegadoZipFile[] = [];
  error: string = '';
}

/** 文件端口：备份文本落盘 / 读取（默认实现写 filesDir/backup/） */
export interface BackupFilePort {
  saveText(fileName: string, content: string): Promise<string>;
  readText(path: string): Promise<string>;
}

/** 备份文件名：legado_<UTC时间戳>.json（同 legado Backup.kt 的命名习惯） */
export function backupFileName(nowMs: number, deviceName: string = ''): string {
  const t: number = Number.isFinite(nowMs) && nowMs > 0 ? Math.floor(nowMs) : 0;
  const dev: string = sanitizeDeviceName(deviceName);
  // 设备名放末尾：前缀 legado_backup_ + 时间戳必须还在原位，
  // 否则远端列表的时间排序和 backupFileTime 解析都会错位。
  return dev.length > 0 ? `legado_backup_${t}_${dev}.json` : `legado_backup_${t}.json`;
}

/**
 * 设备名清洗：只留字母数字下划线中文，其余换成下划线，最长 24。
 *
 * 它会被拼进文件名、再拼进 WebDAV 的 URL 路径 —— 带 / 或 ? 会直接
 * 把远端目录结构弄坏，带空格在部分服务端会被转义成 %20 后对不上。
 */
export function sanitizeDeviceName(raw: string): string {
  const t: string = raw.trim();
  if (t.length === 0) {
    return '';
  }
  return t.replace(/[^A-Za-z0-9_\u4e00-\u9fa5]/g, '_').substring(0, 24);
}

/**
 * 备份范围：让用户关掉不想备份的部分。
 *
 * 上游 BackupConfigScreen 里是「备份/恢复忽略项（config 与 db 两类）」。这里只做
 * 数据面的四类（书源 / 书架 / 分组 / 替换规则）—— config 那一类（阅读设置、主题等）
 * 目前根本没有进快照结构，给它做开关只会是个点了不生效的空开关。
 */
export class BackupScope {
  bookSources: boolean = true;
  books: boolean = true;
  bookGroups: boolean = true;
  replaceRules: boolean = true;
  /* ── v2 新增四类。默认全开：换机后最痛的就是「阅读记录和设置全没了」 ── */
  bookmarks: boolean = true;
  readRecords: boolean = true;
  rssSources: boolean = true;
  settings: boolean = true;

  /** 八类全关 = 没有可备份的东西，备份前必须拦下 */
  isEmpty(): boolean {
    return !this.bookSources && !this.books && !this.bookGroups && !this.replaceRules
      && !this.bookmarks && !this.readRecords && !this.rssSources && !this.settings;
  }

  /** 被排除的类别名（用于「本次已跳过 X」这类如实提示） */
  excludedNames(): string[] {
    const out: string[] = [];
    if (!this.bookSources) {
      out.push('书源');
    }
    if (!this.books) {
      out.push('书架');
    }
    if (!this.bookGroups) {
      out.push('分组');
    }
    if (!this.replaceRules) {
      out.push('替换规则');
    }
    if (!this.bookmarks) {
      out.push('书签');
    }
    if (!this.readRecords) {
      out.push('阅读记录');
    }
    if (!this.rssSources) {
      out.push('RSS 订阅');
    }
    if (!this.settings) {
      out.push('设置');
    }
    return out;
  }
}

/**
 * 按范围裁剪快照，返回新对象（不改入参）。
 *
 * 被排除的类别留空数组而不是删字段：快照的 shapes 保持一致，恢复侧不用到处判
 * undefined，counts() 也能如实显示 0。
 */
export function applyBackupScope(snap: BackupSnapshot, scope: BackupScope): BackupSnapshot {
  const out: BackupSnapshot = new BackupSnapshot();
  out.version = snap.version;
  out.createdAt = snap.createdAt;
  out.bookSources = scope.bookSources ? snap.bookSources : [];
  out.books = scope.books ? snap.books : [];
  out.bookGroups = scope.bookGroups ? snap.bookGroups : [];
  out.replaceRules = scope.replaceRules ? snap.replaceRules : [];
  out.bookmarks = scope.bookmarks ? snap.bookmarks : [];
  out.readRecords = scope.readRecords ? snap.readRecords : [];
  out.readRecordDetails = scope.readRecords ? snap.readRecordDetails : [];
  out.readRecordSessions = scope.readRecords ? snap.readRecordSessions : [];
  out.rssSources = scope.rssSources ? snap.rssSources : [];
  out.settings = scope.settings ? snap.settings : [];
  return out;
}

/** 备份文件名 → 时间戳（解析不出返回 0） */
export function backupFileTime(fileName: string): number {
  const m: string = 'legado_backup_';
  const at: number = fileName.indexOf(m);
  if (at < 0) {
    return 0;
  }
  const rest: string = fileName.substring(at + m.length).replace('.json', '');
  // 只取开头的连续数字：文件名可能带设备名后缀（legado_backup_1234_手机A.json），
  // 直接 Number() 会得到 NaN，那些备份在列表里就全变成「未知时间」了。
  const digits: RegExpExecArray | null = /^[0-9]+/.exec(rest);
  if (digits === null) {
    return 0;
  }
  const n: number = Number(digits[0]);
  return Number.isFinite(n) && n > 0 ? Math.floor(n) : 0;
}

/** 时间戳 → 本地展示（本地时区，页面直接绑） */
export function formatBackupTime(nowMs: number): string {
  if (!Number.isFinite(nowMs) || nowMs <= 0) {
    return '未知时间';
  }
  const d: Date = new Date(nowMs);
  const pad = (n: number): string => (n < 10 ? '0' + String(n) : String(n));
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} `
    + `${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

/** 恢复前置校验：返回可直接展示的中文原因，空串 = 通过 */
export function validateRestore(preview: BackupParseResult): string {
  if (!preview.ok || preview.snapshot === null) {
    return preview.error.length > 0 ? preview.error : '备份文件无法解析';
  }
  if (preview.snapshot.isEmpty()) {
    return '备份内容为空（四类数据都没有），无需恢复';
  }
  if (preview.version > BACKUP_VERSION) {
    return `备份版本 ${preview.version} 高于当前程序支持的 ${BACKUP_VERSION}，请先升级`;
  }
  return '';
}

/** 恢复汇总（扁平字段：页面直接绑，聚合在 VM 里算） */
export class RestoreSummary {
  sourcesAdded: number = 0;
  sourcesUpdated: number = 0;
  sourcesSkipped: number = 0;
  booksRestored: number = 0;
  rulesRestored: number = 0;
  /* ── v2 四类 ── */
  bookmarksRestored: number = 0;
  readRecordsRestored: number = 0;
  rssRestored: number = 0;
  settingsRestored: number = 0;
  bookGroupsRestored: number = 0;
  /** 分组恢复失败时的如实标注（成功为空） */
  groupsNote: string = '';
  isEmpty(): boolean {
    return this.sourcesAdded === 0 && this.sourcesUpdated === 0 && this.sourcesSkipped === 0
      && this.booksRestored === 0 && this.rulesRestored === 0 && this.bookGroupsRestored === 0
      && this.bookmarksRestored === 0 && this.readRecordsRestored === 0
      && this.rssRestored === 0 && this.settingsRestored === 0;
  }
  text(): string {
    return `书源 新增${this.sourcesAdded}/更新${this.sourcesUpdated}/跳过${this.sourcesSkipped}`
      + ` · 书籍 ${this.booksRestored} · 规则 ${this.rulesRestored} · 分组 ${this.bookGroupsRestored}`
      + ` · 书签 ${this.bookmarksRestored} · 阅读记录 ${this.readRecordsRestored}`
      + ` · RSS ${this.rssRestored} · 设置 ${this.settingsRestored}${this.groupsNote}`;
  }
}

/** BookSourceMergeResult → 汇总字段（服务层字段名在此对齐，改字段只动这里） */
export function summaryFromMerge(result: BookSourceMergeResult): RestoreSummary {
  const s: RestoreSummary = new RestoreSummary();
  s.sourcesAdded = result.inserted;
  s.sourcesUpdated = result.updated;
  s.sourcesSkipped = result.skipped;
  return s;
}

/**
 * 等一会儿。ArkTS 没有内置 sleep，这里用 Promise 包一层 setTimeout。
 * 只用于「等正在进行的网络操作结束」，不参与业务时序。
 */
function sleepMs(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout((): void => {
      resolve();
    }, ms);
  });
}

export class BackupViewModel {
  private dataPort: BackupDataPort;
  private filePort: BackupFilePort;

  // ── 备份侧 ──
  lastSavedPath: string = '';
  lastSavedName: string = '';

  // ── 预览（恢复侧第一步：读文件 → parse → 预览） ──
  previewOk: boolean = false;
  previewVersion: number = 0;
  previewTime: string = '';
  previewDescribe: string = '';
  previewError: string = '';
  /** 当前预览中的快照（确认恢复时直接用，避免二次解析） */
  private previewSnapshot: BackupSnapshot | null = null;

  // ── 恢复设置 ──
  /** 书源冲突策略：0 覆盖 / 1 跳过 / 2 新建副本（默认覆盖，同 legado Restore） */
  sourceMergeMode: BookSourceMergeMode = BookSourceMergeMode.OVERWRITE;

  // ── 恢复结果 ──
  summary: RestoreSummary | null = null;

  // ── UI 状态 ──
  busy: boolean = false;
  /** 最近一步进度文案（页面也可直接读；真正驱动界面的是 onStep 回调） */
  progressText: string = '';
  errorText: string = '';
  toastText: string = '';

  constructor(dataPort: BackupDataPort, filePort: BackupFilePort) {
    this.dataPort = dataPort;
    this.filePort = filePort;
  }

  /** 上报一步进度（没注入回调时只留字段，不报错） */
  private report(onStep: BackupProgress | undefined, text: string): void {
    this.progressText = text;
    if (onStep !== undefined) {
      onStep(text);
    }
  }

  /**
   * 采集 + 序列化，**不落盘**。页面用系统文件选择器自己选落点时调这个。
   *
   * 为什么要单独抽一个：`createBackup` 走 `filePort.saveText`，而默认装配是
   * `MemoryBackupFilePort`（内存 Map）—— 备份根本没写到用户能访问的地方。
   * 抽出来后页面可以拿 text 交给 picker 写到用户选的位置。
   *
   * @returns { name, text }；范围全关 / 没有数据时 text 为空串
   */
  async buildBackupText(nowMs: number, onStep?: BackupProgress): Promise<BackupTextResult> {
    const out: BackupTextResult = new BackupTextResult();
    try {
      if (this.backupScope.isEmpty()) {
        out.error = '备份范围全关了，至少保留一类数据';
        return out;
      }
      this.report(onStep, '正在收集要备份的数据…');
      const collected: BackupSnapshot = await this.dataPort.collect();
      const snap: BackupSnapshot = applyBackupScope(collected, this.backupScope);
      if (snap.isEmpty()) {
        out.error = '当前没有可备份的数据（书源/书籍/规则都是空的）';
        return out;
      }
      this.report(onStep, '正在生成备份文件…');
      out.text = BackupManager.serialize(snap, true);
      out.name = backupFileName(nowMs, this.wdDeviceName);
      out.ok = out.text.length > 0;
      if (!out.ok) {
        out.error = '备份内容为空';
      }
    } catch (raw) {
      out.error = '备份失败：' + String(raw);
    }
    return out;
  }

  /** 采集 + 序列化 + 落盘（走 filePort；默认装配是内存端口，仅用于应用内恢复） */
  async createBackup(nowMs: number, onStep?: BackupProgress): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.errorText = '';
    try {
      const built: BackupTextResult = await this.buildBackupText(nowMs, onStep);
      if (!built.ok) {
        this.toastText = built.error;
        this.errorText = built.error;
        return;
      }
      const path: string = await this.filePort.saveText(built.name, built.text);
      this.lastSavedPath = path;
      this.lastSavedName = built.name;
      this.toastText = `已备份到 ${built.name}`;
    } catch (raw) {
      this.errorText = '备份失败：' + String(raw);
    } finally {
      this.busy = false;
    }
  }

  /**
   * 采集 → 范围裁剪 → Legado ZIP 文件列表。
   * 真正的 ZIP 压缩由页面层 zlib 完成；本方法保持纯逻辑，便于单测。
   */
  async buildLegadoZip(nowMs: number, onStep?: BackupProgress): Promise<LegadoZipBuildResult> {
    const out: LegadoZipBuildResult = new LegadoZipBuildResult();
    try {
      if (this.backupScope.isEmpty()) {
        out.error = '备份范围全关了，至少保留一类数据';
        return out;
      }
      this.report(onStep, '正在收集要备份的数据…');
      const collected: BackupSnapshot = await this.dataPort.collect();
      const snap: BackupSnapshot = applyBackupScope(collected, this.backupScope);
      if (snap.isEmpty()) {
        out.error = '当前没有可备份的数据（书源/书籍/规则都是空的）';
        return out;
      }
      this.report(onStep, '正在生成 Legado 备份文件…');
      out.files = buildLegadoZipFiles(snap);
      const t: number = Number.isFinite(nowMs) && nowMs > 0 ? Math.floor(nowMs) : Date.now();
      out.name = `legado_backup_${t}.zip`;
      out.ok = out.files.length > 0;
      if (!out.ok) {
        out.error = 'Legado 备份内容为空';
      }
    } catch (raw) {
      out.error = 'Legado 备份生成失败：' + String(raw);
    }
    return out;
  }

  /** 解析已解压的 Legado JSON 文件 → 预览字段（之后走同一个 restore 流程） */
  previewLegadoZipFiles(files: LegadoZipFile[]): void {
    this.errorText = '';
    this.resetPreview();
    this.applyParsed(parseLegadoZipFiles(files));
  }

  /** 读取备份文本 → 解析 → 预览字段（不落库） */
  async previewBackup(path: string, onStep?: BackupProgress): Promise<void> {
    if (this.busy || path.length === 0) {
      return;
    }
    this.busy = true;
    this.errorText = '';
    this.resetPreview();
    try {
      this.report(onStep, '正在读取备份文件…');
      const text: string = await this.filePort.readText(path);
      this.report(onStep, '正在解析备份内容…');
      this.applyParsed(BackupManager.parse(text));
      this.report(onStep, '解析完成');
    } catch (raw) {
      this.errorText = '读取备份失败：' + String(raw);
    } finally {
      this.busy = false;
    }
  }

  /** 直接解析文本（页面从文件选择器拿到内容时用） */
  previewText(text: string): void {
    this.errorText = '';
    this.resetPreview();
    this.applyParsed(BackupManager.parse(text));
  }

  private resetPreview(): void {
    this.previewOk = false;
    this.previewVersion = 0;
    this.previewTime = '';
    this.previewDescribe = '';
    this.previewError = '';
    this.previewSnapshot = null;
    this.summary = null;
  }

  private applyParsed(result: BackupParseResult): void {
    this.previewOk = result.ok;
    this.previewVersion = result.version;
    if (!result.ok || result.snapshot === null) {
      this.previewError = result.error;
      this.previewSnapshot = null;
      return;
    }
    const snap: BackupSnapshot = result.snapshot;
    this.previewSnapshot = snap;
    this.previewTime = formatBackupTime(snap.createdAt);
    let desc: string = BackupManager.describe(snap);
    if (result.skippedItems !== undefined && result.skippedItems > 0) {
      desc += ` · 跳过 ${result.skippedItems} 条无法解析的条目`;
    }
    this.previewDescribe = desc;
    this.previewError = validateRestore(result);
  }

  /** 预览通过才允许恢复（页面按钮 enabled 绑它） */
  canRestore(): boolean {
    return this.previewOk && this.previewSnapshot !== null && this.previewError.length === 0;
  }

  setSourceMergeMode(mode: BookSourceMergeMode): void {
    this.sourceMergeMode = mode;
  }

  /** 书源冲突策略文案（页面直接绑） */
  sourceMergeModeLabel(): string {
    switch (this.sourceMergeMode) {
      case BookSourceMergeMode.OVERWRITE:
        return '覆盖同名书源';
      case BookSourceMergeMode.SKIP:
        return '保留现有（跳过）';
      case BookSourceMergeMode.DUPLICATE:
        return '新建副本';
      default:
        return '覆盖同名书源';
    }
  }

  /** 执行恢复（危险操作：页面二次确认后调用；预览快照为空时拒绝并提示） */
  async restore(onStep?: BackupProgress): Promise<void> {
    if (this.previewSnapshot === null) {
      this.toastText = '请先解析备份文件';
      return;
    }
    if (this.busy) {
      return;
    }
    if (!this.canRestore()) {
      this.toastText = this.previewError.length > 0 ? this.previewError : '请先选择备份文件';
      return;
    }
    this.busy = true;
    this.errorText = '';
    try {
      const snap: BackupSnapshot = this.previewSnapshot;
      // 逐类上报：恢复里最耗时的是逐条 insert，一类数据几千条时能等十几秒，
      // 不告诉用户在做什么，看起来就像卡死了。
      this.report(onStep, `正在恢复书源（${countOf(snap.bookSources)} 个）…`);
      const merge: BookSourceMergeResult =
        await this.dataPort.restoreSources(snap, this.sourceMergeMode);
      const s: RestoreSummary = summaryFromMerge(merge);
      this.report(onStep, `正在恢复书架（${countOf(snap.books)} 本）…`);
      s.booksRestored = await this.dataPort.restoreBooks(snap);
      this.report(onStep, `正在恢复替换规则（${countOf(snap.replaceRules)} 条）…`);
      s.rulesRestored = await this.dataPort.restoreRules(snap);
      this.report(onStep, `正在恢复分组（${countOf(snap.bookGroups)} 个）…`);
      s.bookGroupsRestored = await this.dataPort.restoreGroups(snap);
      // v2 四类。顺序放在书籍之后：书签/阅读记录都以书名+作者为业务键，
      // 书先进库，统计页打开时关联得上。
      this.report(onStep, `正在恢复书签（${countOf(snap.bookmarks)} 条）…`);
      s.bookmarksRestored = await this.dataPort.restoreBookmarks(snap);
      this.report(onStep, '正在恢复阅读记录…');
      s.readRecordsRestored = await this.dataPort.restoreReadRecords(snap);
      this.report(onStep, `正在恢复 RSS 订阅（${countOf(snap.rssSources)} 个）…`);
      s.rssRestored = await this.dataPort.restoreRssSources(snap);
      this.report(onStep, '正在恢复应用设置…');
      s.settingsRestored = await this.dataPort.restoreSettings(snap);
      this.summary = s;
      this.toastText = s.isEmpty() ? '备份与现有数据一致，未做修改' : '恢复完成';
    } catch (raw) {
      this.errorText = '恢复失败：' + String(raw);
    } finally {
      this.busy = false;
    }
  }


  // WebDAV 表单（页面 TextInput 双向镜像）
  wdBaseUrl: string = '';
  wdUsername: string = '';
  wdPassword: string = '';
  wdRemoteDir: string = '';
  /** 设备名（拼进远端备份文件名，用于多设备同目录区分） */
  wdDeviceName: string = '';
  /** 备份范围（本地与 WebDAV 两条备份路径共用同一份设置） */
  backupScope: BackupScope = new BackupScope();

  // WebDAV 状态
  wdChecked: boolean = false;
  wdCheckMessage: string = '';
  wdBackups: WebDavEntry[] = [];
  wdLastError: string = '';

  private webDavPort: WebDavPort | null = null;

  /** 构造后注入（避免改两个构造签名；测试/页面各注各的） */
  setWebDavPort(port: WebDavPort): void {
    this.webDavPort = port;
  }

  /** 当前进行中的 preferences 加载（页面与按钮可能同时要它，避免读两遍） */
  private prefsLoadPromise: Promise<void> | null = null;

  /**
   * 确保已保存的 WebDAV 设置已经读进内存。
   *
   * 为什么需要它：页面 `aboutToAppear` 里调 `loadWebDavPrefs()` 只能 fire-and-forget
   * （生命周期函数不能 await），而它内部要 await preferences 打开文件。
   * 用户从首页点「备份」往往比这个异步快 —— 那时 `wdBaseUrl` 还是空串，
   * `webDavFormError()` 就报「请填写服务器地址」，看起来像「设置没保存」。
   *
   * 所以凡是依赖地址/账号的入口，动手前都先 await 这里：内存里已有值就直接返回，
   * 没有才真去读一次。任何入口（首页卡片、备份页按钮、重启后直接点）都不会再踩这个时间差。
   */
  async ensureWebDavPrefsLoaded(): Promise<void> {
    if (this.prefsCtx === null) {
      return;
    }
    if (this.wdBaseUrl.trim().length > 0) {
      return;
    }
    if (this.prefsLoadPromise !== null) {
      await this.prefsLoadPromise;
      return;
    }
    this.prefsLoadPromise = this.loadWebDavPrefs();
    try {
      await this.prefsLoadPromise;
    } finally {
      this.prefsLoadPromise = null;
    }
  }

  /** 读回上次保存的 WebDAV 连接信息（含密码，密码处理口径见文件头的键名注释） */
  async loadWebDavPrefs(): Promise<void> {
    if (this.prefsCtx === null) {
      return;
    }
    try {
      this.wdBaseUrl = await AppPrefs.getString(this.prefsCtx, PREF_WD_BASE_URL, '');
      this.wdUsername = await AppPrefs.getString(this.prefsCtx, PREF_WD_USERNAME, '');
      this.wdPassword = await AppPrefs.getString(this.prefsCtx, PREF_WD_PASSWORD, '');
      this.wdRemoteDir = await AppPrefs.getString(this.prefsCtx, PREF_WD_BACKUP_REMOTE_DIR, '');
      this.wdDeviceName = await AppPrefs.getString(this.prefsCtx, PREF_WD_BACKUP_DEVICE_NAME, '');
    } catch (raw) {
      this.wdLastError = '读取已保存的 WebDAV 设置失败：'
        + (raw instanceof Error ? (raw as Error).message : `${raw}`);
    }
  }

  /**
   * 保存 WebDAV 连接信息（**含密码**）。
   *
   * 用户报「WebDAV 设置保存不了」的根因就在这里：这五个字段以前只活在内存里，
   * 退出页面或重启就没了，而页面上也没有任何保存入口。
   *
   * 返回是否写入成功（页面据此给提示，而不是无条件弹「已保存」）。
   */
  async saveWebDavPrefs(): Promise<boolean> {
    if (this.prefsCtx === null) {
      return false;
    }
    try {
      await AppPrefs.setString(this.prefsCtx, PREF_WD_BASE_URL, this.wdBaseUrl.trim());
      await AppPrefs.setString(this.prefsCtx, PREF_WD_USERNAME, this.wdUsername.trim());
      // 密码不做 trim：首尾空格有可能是密码的一部分（坚果云等应用密码常带特殊尾部字符）
      await AppPrefs.setString(this.prefsCtx, PREF_WD_PASSWORD, this.wdPassword);
      await AppPrefs.setString(this.prefsCtx, PREF_WD_BACKUP_REMOTE_DIR, this.wdRemoteDir.trim());
      await AppPrefs.setString(this.prefsCtx, PREF_WD_BACKUP_DEVICE_NAME, this.wdDeviceName.trim());
      return true;
    } catch (raw) {
      this.wdLastError = '保存 WebDAV 设置失败：'
        + (raw instanceof Error ? (raw as Error).message : `${raw}`);
      return false;
    }
  }

  /** 表单 → 配置（trim + 校验；message 空 = 合法） */
  webDavConfig(): WebDavConfig {
    const cfg: WebDavConfig = new WebDavConfig();
    cfg.baseUrl = this.wdBaseUrl.trim();
    cfg.username = this.wdUsername.trim();
    cfg.password = this.wdPassword;
    cfg.remoteDir = this.wdRemoteDir.trim().length > 0 ? this.wdRemoteDir.trim() : cfg.remoteDir;
    cfg.deviceName = this.wdDeviceName.trim();
    return cfg;
  }

  webDavFormError(): string {
    const cfg: WebDavConfig = this.webDavConfig();
    if (cfg.baseUrl.length === 0) {
      return '请填写服务器地址';
    }
    if (!cfg.baseUrl.startsWith('http://') && !cfg.baseUrl.startsWith('https://')) {
      return '地址需以 http(s):// 开头';
    }
    if (cfg.username.length === 0) {
      return '请填写账号';
    }
    return '';
  }

  /** 测试连接 + 拉备份列表（一次完成，列表为空也视为连通） */
  async webDavCheck(): Promise<void> {
    // 先用已保存的连接信息兜底，否则「刚进页面立刻点连接」会误报没填地址
    await this.ensureWebDavPrefsLoaded();
    const formError: string = this.webDavFormError();
    if (formError.length > 0) {
      this.wdLastError = formError;
      this.toastText = formError;
      return;
    }
    // 撞 busy 原来是静默 return（点「连接」没反应）；改成排队等前一个操作
    if (!(await this.waitBusyClear(12000))) {
      this.wdCheckMessage = '前一个操作超过 12 秒还没结束，请稍后再试';
      this.errorText = this.wdCheckMessage;
      return;
    }
    if (this.webDavPort === null) {
      this.toastText = 'WebDAV 未装配';
      return;
    }
    this.busy = true;
    this.wdLastError = '';
    try {
      const cfg: WebDavConfig = this.webDavConfig();
      const result: WebDavResult = await this.webDavPort.check(cfg);
      if (!result.ok) {
        this.wdChecked = false;
        this.wdCheckMessage = `连接失败：${result.message}`;
        // errorText 是页面（首页/备份页）读的错误字段，不同步就会「连接失败但界面没反应」
        this.errorText = this.wdCheckMessage;
        return;
      }
      this.wdChecked = true;
      this.wdBackups = await this.webDavPort.listBackups(cfg);
      this.wdCheckMessage = `连接成功，远端备份 ${this.wdBackups.length} 个`;
      this.toastText = 'WebDAV 连接成功';
    } catch (raw) {
      this.wdChecked = false;
      this.wdLastError = 'WebDAV 异常：' + String(raw);
      this.errorText = this.wdLastError;
    } finally {
      this.busy = false;
    }
  }

  /** 云备份：采集当前数据 → 上传（文件名复用本地命名习惯） */
  /**
   * 等当前正在进行的操作结束。
   *
   * 为什么排队而不是直接拒绝：用户点那一下的瞬间，后台可能正有个 webDavCheck
   * （打开恢复列表时触发）或上传在跑，而列表/按钮并没有禁用态。直接 return 或
   * 报「上一个操作还在进行」等于把一次正常点击丢掉；正确做法是等它结束再接着做。
   *
   * 返回 true = 等到空闲；false = 超时（这时才该报错）。
   */
  private async waitBusyClear(timeoutMs: number): Promise<boolean> {
    const step: number = 120;
    let waited: number = 0;
    while (this.busy && waited < timeoutMs) {
      await sleepMs(step);
      waited += step;
    }
    return !this.busy;
  }

  /** preferences 用的 context（页面注入；为 null 时跳过时间戳记录，不影响备份本身） */
  private prefsCtx: common.Context | null = null;

  /** 注入 context（BackupPage aboutToAppear 调） */
  setPrefsContext(ctx: common.Context): void {
    this.prefsCtx = ctx;
  }

  /** 记录最近备份成功时间（首页 WebDAV 卡片展示用）；失败不打断备份流程 */
  private async markBackedUp(nowMs: number): Promise<void> {
    if (this.prefsCtx === null) {
      return;
    }
    try {
      await AppPrefs.setString(this.prefsCtx, PREF_LAST_BACKUP_AT, `${nowMs}`);
    } catch (e) {
      // preferences 写失败不影响已完成的备份结果
    }
  }

  async webDavBackup(nowMs: number, onStep?: BackupProgress): Promise<void> {
    // 同 webDavCheck：首页点「备份」时页面刚创建，设置可能还没读回来
    await this.ensureWebDavPrefsLoaded();
    const formError: string = this.webDavFormError();
    if (formError.length > 0) {
      this.toastText = formError;
      return;
    }
    // 同上：撞 busy 原来静默 return，用户体感「点了备份没反应」
    if (!(await this.waitBusyClear(12000))) {
      this.errorText = '前一个操作超过 12 秒还没结束，请稍后再试';
      this.toastText = this.errorText;
      return;
    }
    if (this.webDavPort === null) {
      this.toastText = 'WebDAV 未装配';
      return;
    }
    this.busy = true;
    this.wdLastError = '';
    try {
      if (this.backupScope.isEmpty()) {
        this.toastText = '备份范围全关了，至少保留一类数据';
        return;
      }
      this.report(onStep, '正在收集要备份的数据…');
      const wdCollected: BackupSnapshot = await this.dataPort.collect();
      const snap: BackupSnapshot = applyBackupScope(wdCollected, this.backupScope);
      if (snap.isEmpty()) {
        this.toastText = '当前没有可备份的数据';
        return;
      }
      const cfg: WebDavConfig = this.webDavConfig();
      // 远端文件名必须走 BackupManager 的口径（连字符 + 版本 + 设备名）：
      // 早先这里用本地的 backupFileName()（下划线、无设备名），
      // 而远端列表按 BACKUP_FILE_PREFIX 筛选，传上去的文件永远列不出来。
      this.report(onStep, '正在上传到 WebDAV…');
      const name: string = BackupManager.defaultFileName(nowMs, this.wdDeviceName);
      const result: WebDavResult = await this.webDavPort.uploadSnapshot(cfg, name, snap);
      if (!result.ok) {
        this.wdLastError = `上传失败：${result.message}`;
        return;
      }
      this.lastSavedName = name;
      this.toastText = `已上传 ${name}`;
      await this.markBackedUp(nowMs);
      this.wdBackups = await this.webDavPort.listBackups(cfg);
    } catch (raw) {
      this.wdLastError = '云备份异常：' + String(raw);
    } finally {
      this.busy = false;
    }
  }

  /** 云恢复：下载远端备份 → 走与本地相同的预览（确认后走 restore()） */
  async webDavPullPreview(fileName: string, onStep?: BackupProgress): Promise<void> {
    // 这几条提前返回以前只弹个 toast 或干脆静默，界面上的 previewError 还是空的，
    // 于是兜底文案「远端备份解析失败」把真正的原因盖掉了 —— 用户只看到「解析失败」，
    // 我们这边也拿不到任何线索。现在每条都写进 previewError。
    // 等前一个操作结束（打开恢复列表时的 webDavCheck 常还在跑），别把这次点击丢掉
    if (!(await this.waitBusyClear(12000))) {
      this.previewOk = false;
      this.previewError = '前一个操作超过 12 秒还没结束，请稍后再试';
      this.toastText = this.previewError;
      return;
    }
    if (fileName.length === 0) {
      this.previewOk = false;
      this.previewError = '没有选中要恢复的备份文件';
      this.toastText = this.previewError;
      return;
    }
    await this.ensureWebDavPrefsLoaded();
    const formError: string = this.webDavFormError();
    if (formError.length > 0) {
      this.previewOk = false;
      this.previewError = 'WebDAV 设置不完整：' + formError;
      this.toastText = formError;
      return;
    }
    if (this.webDavPort === null) {
      this.previewOk = false;
      this.previewError = 'WebDAV 未装配（内部错误：端口为空）';
      this.toastText = 'WebDAV 未装配';
      return;
    }
    this.busy = true;
    this.wdLastError = '';
    this.resetPreview();
    try {
      const cfg: WebDavConfig = this.webDavConfig();
      this.report(onStep, `正在下载远端备份（${fileName}）…`);
      const parsed: BackupParseResult = await this.webDavPort.downloadSnapshot(cfg, fileName);
      this.report(onStep, '正在解析备份内容…');
      this.applyParsed(parsed);
      if (!parsed.ok && this.previewError.length === 0) {
        // 兜底：任何一条失败路径都不该留下空原因
        this.previewError = '远端备份解析失败（未提供原因）';
      }
      this.toastText = this.previewOk ? '已下载并解析，请确认后恢复' : '解析失败';
    } catch (raw) {
      // 这里原来只写 wdLastError —— 恢复浮层根本不读它，于是界面拿到的 previewError
      // 还是空串，只能显示兜底文案「远端备份解析失败」，真原因（比如解析时抛异常）
      // 就这么丢掉了。异常必须同时落到界面会读的字段上。
      const detail: string = '下载备份异常：' + String(raw);
      this.wdLastError = detail;
      this.previewOk = false;
      this.previewError = detail;
      this.toastText = '下载备份失败';
    } finally {
      this.busy = false;
    }
  }
}

/** 进程内文件端口兜底（真实落盘由装配层注入 fileIo 实现；重启丢失） */
export class MemoryBackupFilePort implements BackupFilePort {
  private data: Map<string, string> = new Map<string, string>();
  async saveText(fileName: string, content: string): Promise<string> {
    this.data.set(fileName, content);
    return 'memory://backup/' + fileName;
  }
  async readText(path: string): Promise<string> {
    const name: string = path.indexOf('/') >= 0 ? path.substring(path.lastIndexOf('/') + 1) : path;
    const value: string | undefined = this.data.get(name);
    if (value === undefined) {
      throw new Error('备份文件不存在：' + name);
    }
    return value;
  }
}

/** 默认装配：真实 DAO 落库（页面 import 用；分组无 DAO，恢复侧不落库） */
export class DefaultBackupDataPort implements BackupDataPort {
  /**
   * 设置项读写要 Context（preferences 是应用级沙箱能力）。
   * 不传就只备份数据类、跳过设置，并在日志口径上如实降级，而不是抛错让整份备份失败。
   */
  private ctx: common.Context | null = null;

  constructor(ctx: common.Context | null = null) {
    this.ctx = ctx;
  }

  async collect(): Promise<BackupSnapshot> {
    const store = await DbProvider.awaitStore();
    const sourceDao: BookSourceDao = new BookSourceDao(store);
    const bookDao: BookDao = new BookDao(store);
    const ruleDao: ReplaceRuleDao = new ReplaceRuleDao(store);
    const groupDao: BookGroupDao = new BookGroupDao(store);
    const groups: BookGroup[] = await groupDao.all();
    const snap: BackupSnapshot =
      await BackupManager.collectFromDaos(sourceDao, bookDao, ruleDao, groups, Date.now());
    // v2：书签 / 阅读记录三表 / RSS。单表读失败只跳过该表（见 collectExtras 注释）
    await BackupManager.collectExtras(snap, new BookmarkDao(store),
      new ReadRecordDao(store), new RssSourceDao(store));
    // 设置：逐项按声明类型读，读不到就不放进去（不制造「有这一项但值是默认值」的假象）
    // 用本地常量而不是直接读 this.ctx：ArkTS 严格空检查不会对属性访问做收窄
    const ctx: common.Context | null = this.ctx;
    if (ctx !== null) {
      for (const def of BACKUP_SETTING_DEFS) {
        const item = new BackupSetting();
        item.key = def.key;
        if (def.numeric) {
          const n: number = await AppPrefs.getNumber(ctx, def.key, 0);
          item.value = `${n}`;
        } else {
          item.value = await AppPrefs.getString(ctx, def.key, '');
        }
        snap.settings.push(item);
      }
    }
    return snap;
  }

  restoreBookmarks(snap: BackupSnapshot): Promise<number> {
    return this.withStore(async (store): Promise<number> => {
      return BackupManager.restoreBookmarks(new BookmarkDao(store), snap);
    });
  }

  restoreReadRecords(snap: BackupSnapshot): Promise<number> {
    return this.withStore(async (store): Promise<number> => {
      return BackupManager.restoreReadRecords(new ReadRecordDao(store), snap);
    });
  }

  restoreRssSources(snap: BackupSnapshot): Promise<number> {
    return this.withStore(async (store): Promise<number> => {
      return BackupManager.restoreRssSources(new RssSourceDao(store), snap);
    });
  }

  /** 恢复设置：按 BACKUP_SETTING_DEFS 的类型写回，未登记的键忽略 */
  async restoreSettings(snap: BackupSnapshot): Promise<number> {
    const ctx: common.Context | null = this.ctx;
    if (ctx === null || snap.settings.length === 0) {
      return 0;
    }
    let wrote: number = 0;
    for (const item of snap.settings) {
      let def: BackupSettingDef | null = null;
      for (const d of BACKUP_SETTING_DEFS) {
        if (d.key === item.key) {
          def = d;
          break;
        }
      }
      if (def === null) {
        continue;
      }
      if (def.numeric) {
        const n: number = Number.parseInt(item.value, 10);
        await AppPrefs.setNumber(ctx, def.key, Number.isNaN(n) ? 0 : n);
      } else {
        await AppPrefs.setString(ctx, def.key, item.value);
      }
      wrote++;
    }
    return wrote;
  }
  restoreSources(snap: BackupSnapshot, mode: BookSourceMergeMode): Promise<BookSourceMergeResult> {
    return this.withStore(async (store): Promise<BookSourceMergeResult> => {
      return BackupManager.restoreBookSources(new BookSourceDao(store), snap, mode);
    });
  }
  restoreBooks(snap: BackupSnapshot): Promise<number> {
    return this.withStore(async (store): Promise<number> => {
      return BackupManager.restoreBooks(new BookDao(store), snap);
    });
  }
  restoreRules(snap: BackupSnapshot): Promise<number> {
    return this.withStore(async (store): Promise<number> => {
      return BackupManager.restoreReplaceRules(new ReplaceRuleDao(store), snap);
    });
  }
  restoreGroups(snap: BackupSnapshot): Promise<number> {
    return this.withStore(async (store): Promise<number> => {
      const groups: BookGroup[] = BackupManager.groupsToRestore(snap);
      if (groups.length === 0) {
        return 0;
      }
      return new BookGroupDao(store).upsertAll(groups);
    });
  }
  private async withStore<T>(fn: (store: relationalStore.RdbStore) => Promise<T>): Promise<T> {
    const store: relationalStore.RdbStore = await DbProvider.awaitStore();
    return fn(store);
  }
}

// ─────────────────────────── WebDAV（二期卡片，服务层已就绪） ───────────────────────────


/** WebDAV 端口（测试用 Fake；默认实现直接 new WebDavClient） */
export interface WebDavPort {
  check(cfg: WebDavConfig): Promise<WebDavResult>;
  uploadSnapshot(cfg: WebDavConfig, fileName: string, snap: BackupSnapshot): Promise<WebDavResult>;
  downloadSnapshot(cfg: WebDavConfig, fileName: string): Promise<BackupParseResult>;
  listBackups(cfg: WebDavConfig): Promise<WebDavEntry[]>;
}

export class DefaultWebDavPort implements WebDavPort {
  check(cfg: WebDavConfig): Promise<WebDavResult> {
    return new WebDavClient(cfg).check();
  }
  uploadSnapshot(cfg: WebDavConfig, fileName: string, snap: BackupSnapshot): Promise<WebDavResult> {
    return new WebDavClient(cfg).uploadSnapshot(fileName, snap, true);
  }
  downloadSnapshot(cfg: WebDavConfig, fileName: string): Promise<BackupParseResult> {
    return new WebDavClient(cfg).downloadSnapshot(fileName);
  }
  listBackups(cfg: WebDavConfig): Promise<WebDavEntry[]> {
    return new WebDavClient(cfg).listBackups();
  }
}

/** 注意：webDavPort 字段默认为空端口，未注入时 check/backup 直接提示（不抛） */
