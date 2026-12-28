/**
 * 备份恢复页 —— 本地备份（快照→JSON 落盘）+ 恢复（解析→预览→确认→落库）。
 *
 * 迁移自 legado: ui/backup/BackupActivity.kt + ui/backup/RestoreActivity.kt
 * （GPL-3.0）。预览校验/文件名/汇总聚合在 viewmodel/BackupViewModel.ets（可被
 * .compiler 真检查 + Node 转译断言）；本文件只做绑定与转发。
 *
 * 流程（同 legado Restore 的三段式）：
 *   备份：一键采集四类数据 → 序列化 → filesDir/backup/legado_backup_<ts>.json
 *   恢复：选/粘贴备份文本 → 预览（版本/条数/时间 + 校验错误）→ 选书源冲突策略
 *         → 二次确认 → 落库（书源三种合并模式 / 书籍覆盖 bookUrl / 规则按 id）
 *
 * 危险操作约定：恢复落库必须二次确认（Stack 遮罩 @Builder，同 BookshelfPage 模式）。
 * WebDAV 云备份：本页已含「WebDAV 云备份」卡片（连接检查 / 上传快照 / 远端列表 /
 * 拉取恢复），端口在 aboutToAppear 里注入 DefaultWebDavPort。凭据只存在本进程内。
 */

import { BottomSheet } from '../ui/BottomSheet';
import { HIcon } from '../ui/HarmonyIcon';
import { AutoBackupService, PREF_AUTO_BACKUP_ON, PREF_AUTO_ON_EXIT, PREF_AUTO_ON_READ_EXIT,
  PREF_AUTO_INTERVAL_MS, AutoBackupTrigger } from '../backup/AutoBackupService';
import { common } from '@kit.AbilityKit';
import { BackupViewModel, DefaultBackupDataPort, MemoryBackupFilePort, BackupScope,
  DefaultWebDavPort, RestoreSummary, formatBackupTime, BackupTextResult,
  LegadoZipBuildResult } from '../viewmodel/BackupViewModel';
import { WebDavEntry } from '../backup/BackupManager';
import { LegadoZipFile, buildLegadoZipBytes, legadoZipBaseName } from '../backup/LegadoZipCompat';
import { FileUtils } from '../utils/FileUtils';
import zlib from '@ohos.zlib';
import { BookSourceMergeMode } from '../backup/BookSourceIO';
import { ToastHelper } from '../ui/ToastHelper';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { Md3ColorScheme, MD3_RADIUS_LARGE, MD3_TOUCH_TARGET_MIN, ThemeTokens,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { ResourceColorTokens } from '../theme/ResourceColorTokens';
import { router } from '@kit.ArkUI';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { picker } from '@kit.CoreFileKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';

import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_L,
  HMOS_FONT_SUBTITLE_L, HMOS_MARGIN_SIDE, HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD,
  HMOS_RADIUS_SMALL, HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';

const CONFIRM_RESTORE_SHEET_HEIGHT: number = 456;
/** 导入 Legado ZIP 的安全上限（避免异常压缩包拖垮内存/存储） */
const LEGADO_ZIP_MAX_BYTES: number = 64 * 1024 * 1024;
const LEGADO_ZIP_MAX_FILES: number = 200;
const LEGADO_ZIP_MAX_UNPACKED_BYTES: number = 128 * 1024 * 1024;


@Entry
@Component
struct BackupPage {
@StorageLink('appColorScheme') private colors: Md3ColorScheme = ThemeTokens.current();
  @State private vm: BackupViewModel =
    new BackupViewModel(new DefaultBackupDataPort(getContext(this) as common.UIAbilityContext),
      new MemoryBackupFilePort());

  @State private showRestoreConfirm: boolean = false;
  /** 当前操作到哪一步 + 已等待秒数（VM 回调上报） */
  @State private progressText: string = '';
  @State private progressElapsed: number = 0;
  private progressTimer: number = -1;
  /** WebDAV 密码是否明文显示（默认遮住） */
  @State private wdPasswordVisible: boolean = false;
  /** 自动备份开关（总 / 退出 App / 退出阅读页） */
  @State private autoOn: boolean = false;
  @State private autoOnExit: boolean = true;
  @State private autoOnReadExit: boolean = true;
  // 备份范围放页面 @State 而不是 BackupViewModel 字段：BackupViewModel 没有
  // @Observed，改 vm.backupScope.bookSources 这种嵌套属性不会触发刷新，
  // 勾选框会点了不动。备份前用 syncBackupScope() 一次性同步进 vm。
  @State private scopeSources: boolean = true;
  @State private scopeBooks: boolean = true;
  @State private scopeGroups: boolean = true;
  @State private scopeRules: boolean = true;
  @State private scopeBookmarks: boolean = true;
  @State private scopeReadRecords: boolean = true;
  @State private scopeRss: boolean = true;
  @State private scopeSettings: boolean = true;
  /** 三个冲突策略的选中下标（0 覆盖 / 1 跳过 / 2 副本） */
  @State private mergeModeIndex: number = 0;

  aboutToAppear(): void {
    this.vm.setSourceMergeMode(BookSourceMergeMode.OVERWRITE);
    // 注入 context：云备份成功后把时间戳写进 preferences，供首页 WebDAV 卡片展示
    this.vm.setPrefsContext(getContext(this) as common.UIAbilityContext);
    // 装配 WebDAV 端口：之前只在测试里注入过，生产链路恒提示「WebDAV 未装配」（P1）
    this.vm.setWebDavPort(new DefaultWebDavPort());
    // 回填上次保存的 WebDAV 连接信息（含密码，处理口径见 BackupViewModel 键名注释）
    this.vm.loadWebDavPrefs().catch((raw: ESObject): void => {
      console.warn('[BackupPage] 读取 WebDAV 设置失败: ' + `${raw}`);
    });
    // 回填自动备份开关
    const ctx = getContext(this) as common.UIAbilityContext;
    AutoBackupService.isOn(ctx, PREF_AUTO_BACKUP_ON, false).then((v: boolean): void => { this.autoOn = v; });
    AutoBackupService.isOn(ctx, PREF_AUTO_ON_EXIT, true).then((v: boolean): void => { this.autoOnExit = v; });
    AutoBackupService.isOn(ctx, PREF_AUTO_ON_READ_EXIT, true).then((v: boolean): void => { this.autoOnReadExit = v; });
  }

  /**
   * 测试连接：连通后顺手把非凭据字段存下来。
   *
   * 先 toast 再 await 的老写法会把上一次的结果当成这一次的提示（wdCheckMessage 还没更新），
   * 这里改成拿到结果再提示，并且只在真正连通（wdChecked）时才写入 preferences ——
   * 连不上说明地址/账号大概率是错的，存下来只会把错值固化。
   */
  private async runWebDavCheck(): Promise<void> {
    ToastHelper.short('连接中…');
    await this.vm.webDavCheck();
    ToastHelper.short(this.vm.wdCheckMessage.length > 0 ? this.vm.wdCheckMessage : '连接完成');
    if (this.vm.wdChecked) {
      await this.vm.saveWebDavPrefs();
    }
  }

  /** 手动保存（不等测试连接；填完就走也不该丢） */
  private async doSaveWebDavPrefs(): Promise<void> {
    const ok: boolean = await this.vm.saveWebDavPrefs();
    ToastHelper.short(ok ? 'WebDAV 设置已保存' : '保存失败，请重试');
  }

  /** 页面上的 4 个勾选 → vm.backupScope（备份前置一次即可） */
  private syncBackupScope(): void {
    const sc: BackupScope = new BackupScope();
    sc.bookSources = this.scopeSources;
    sc.books = this.scopeBooks;
    sc.bookGroups = this.scopeGroups;
    sc.replaceRules = this.scopeRules;
    sc.bookmarks = this.scopeBookmarks;
    sc.readRecords = this.scopeReadRecords;
    sc.rssSources = this.scopeRss;
    sc.settings = this.scopeSettings;
    this.vm.backupScope = sc;
  }

  /** 被跳过的类别提示；全选时返回空串（不占一行） */
  private excludedScopeText(): string {
    const names: string[] = [];
    if (!this.scopeSources) {
      names.push('书源');
    }
    if (!this.scopeBooks) {
      names.push('书架');
    }
    if (!this.scopeGroups) {
      names.push('分组');
    }
    if (!this.scopeRules) {
      names.push('替换规则');
    }
    if (!this.scopeBookmarks) {
      names.push('书签');
    }
    if (!this.scopeReadRecords) {
      names.push('阅读记录');
    }
    if (!this.scopeRss) {
      names.push('RSS 订阅');
    }
    if (!this.scopeSettings) {
      names.push('应用设置');
    }
    return names.length === 0 ? '' : `本次将跳过：${names.join(' / ')}`;
  }

  /** 设置某一类范围（@Builder 不能收函数，按名字分派） */
  private setScope(label: string, value: boolean): void {
    if (label === '书源') {
      this.scopeSources = value;
    } else if (label === '书架') {
      this.scopeBooks = value;
    } else if (label === '分组') {
      this.scopeGroups = value;
    } else if (label === '替换规则') {
      this.scopeRules = value;
    } else if (label === '书签') {
      this.scopeBookmarks = value;
    } else if (label === '阅读记录') {
      this.scopeReadRecords = value;
    } else if (label === 'RSS 订阅') {
      this.scopeRss = value;
    } else {
      this.scopeSettings = value;
    }
  }

  private beginProgress(first: string): void {
    this.progressText = first;
    this.progressElapsed = 0;
    this.stopProgressTimer();
    this.progressTimer = setInterval((): void => {
      this.progressElapsed = this.progressElapsed + 1;
    }, 1000);
  }

  private endProgress(): void {
    this.stopProgressTimer();
    this.progressText = '';
    this.progressElapsed = 0;
  }

  private stopProgressTimer(): void {
    if (this.progressTimer >= 0) {
      clearInterval(this.progressTimer);
      this.progressTimer = -1;
    }
  }

  aboutToDisappear(): void {
    this.stopProgressTimer();
  }

  /**
   * 鸿蒙 fs.writeSync 对大 ArrayBuffer / 带 byteOffset 的 Uint8Array 视图会报
   * "Invalid argument. Write failed. Invalid arraybuffer or options"（见
   * OpdsDownloadManager 同款处理）。按 1MB 分块、每块独立 ArrayBuffer 写出。
   */
  private writeBytesChunked(fd: number, bytes: Uint8Array): void {
    const CHUNK: number = 1024 * 1024;
    let written: number = 0;
    while (written < bytes.length) {
      const end: number = Math.min(written + CHUNK, bytes.length);
      const chunk: Uint8Array = bytes.subarray(written, end);
      const buf: ArrayBuffer = chunk.buffer.slice(chunk.byteOffset,
        chunk.byteOffset + chunk.byteLength) as ArrayBuffer;
      fs.writeSync(fd, buf);
      written = end;
    }
  }

  /**
   * 导出备份到用户选的位置。
   *
   * 「立即备份」走的是 `createBackup` → `filePort.saveText`，默认装配是
   * `MemoryBackupFilePort`（内存 Map）—— 备份既没落盘，用户也拿不到文件。
   * 这里用 buildBackupText 拿文本，交给系统文件选择器写到用户自己选的地方。
   */
  private exportBackupToFile(): void {
    if (this.vm.busy) {
      return;
    }
    this.vm.busy = true;
    this.vm.errorText = '';
    this.beginProgress('正在生成备份文件…');
    this.vm.buildBackupText(Date.now(), (step: string): void => {
      this.progressText = step;
    }).then((built: BackupTextResult): void => {
      if (!built.ok) {
        this.endProgress();
        this.vm.busy = false;
        this.vm.errorText = built.error;
        ToastHelper.short(built.error);
        return;
      }
      const opts: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      opts.newFileNames = [built.name];
      const pickerInst: picker.DocumentViewPicker = new picker.DocumentViewPicker(getContext(this));
      pickerInst.save(opts).then((uris: string[]): void => {
        if (uris.length === 0) {
          this.endProgress();
          this.vm.busy = false;
          return;                     // 用户取消，不是错误
        }
        try {
          const file: fs.File = fs.openSync(uris[0],
            fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
          try {
            fs.writeSync(file.fd, built.text);
          } finally {
            fs.closeSync(file);
          }
          ToastHelper.long(`备份已导出（${Math.ceil(built.text.length / 1024)} KB）`);
        } catch (raw) {
          ToastHelper.short(`写入备份失败：${raw}`);
        } finally {
          this.endProgress();
          this.vm.busy = false;
        }
      }).catch((raw: ESObject): void => {
        this.endProgress();
        this.vm.busy = false;
        ToastHelper.short(`导出失败：${raw}`);
      });
    }).catch((raw: ESObject): void => {
      this.endProgress();
      this.vm.busy = false;
      ToastHelper.short(`备份失败：${raw}`);
    });
  }

  /**
   * 导出安卓 Legado 兼容 ZIP（根目录放 bookshelf.json 等 9 个 JSON）。
   * 使用纯 JS store ZIP，不依赖系统压缩目录时对顶层目录的处理差异。
   */
  private exportLegadoZipToFile(): void {
    if (this.vm.busy) {
      return;
    }
    this.vm.busy = true;
    this.vm.errorText = '';
    this.beginProgress('正在生成 Legado ZIP…');
    this.vm.buildLegadoZip(Date.now(), (step: string): void => {
      this.progressText = step;
    }).then((built: LegadoZipBuildResult): void => {
      if (!built.ok) {
        this.endProgress();
        this.vm.busy = false;
        this.vm.errorText = built.error;
        ToastHelper.short(built.error);
        return;
      }
      const opts: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      opts.newFileNames = [built.name];
      const pickerInst: picker.DocumentViewPicker = new picker.DocumentViewPicker(getContext(this));
      pickerInst.save(opts).then((uris: string[]): void => {
        if (uris.length === 0) {
          this.endProgress();
          this.vm.busy = false;
          return;
        }
        try {
          const bytes: Uint8Array = buildLegadoZipBytes(built.files);
          const file: fs.File = fs.openSync(uris[0],
            fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
          try {
            this.writeBytesChunked(file.fd, bytes);
          } finally {
            fs.closeSync(file);
          }
          ToastHelper.long(`Legado ZIP 已导出（${Math.ceil(bytes.length / 1024)} KB）`);
        } catch (raw) {
          ToastHelper.short(`写入 Legado ZIP 失败：${raw}`);
        } finally {
          this.endProgress();
          this.vm.busy = false;
        }
      }).catch((raw: ESObject): void => {
        this.endProgress();
        this.vm.busy = false;
        ToastHelper.short(`导出失败：${raw}`);
      });
    }).catch((raw: ESObject): void => {
      this.endProgress();
      this.vm.busy = false;
      ToastHelper.short(`生成 Legado ZIP 失败：${raw}`);
    });
  }

  /** 选择安卓 Legado 备份 ZIP → 解压到缓存 → 读取 JSON → 同一套预览/恢复流程 */
  private async pickLegadoZipFile(): Promise<void> {
    if (this.vm.busy) {
      return;
    }
    const opts: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    opts.maxSelectNumber = 1;
    opts.fileSuffixFilters = ['Legado 备份|.zip'];
    const pickerInst: picker.DocumentViewPicker = new picker.DocumentViewPicker(getContext(this));
    let uris: string[] = [];
    try {
      uris = await pickerInst.select(opts);
    } catch (raw) {
      ToastHelper.short(`选择文件失败：${raw}`);
      return;
    }
    if (uris.length === 0) {
      return;
    }
    this.vm.busy = true;
    const stamp: number = Date.now();
    const zipPath: string = FileUtils.getPath(FileUtils.cacheDir(), [`legado_import_${stamp}.zip`]);
    const destDir: string = FileUtils.getPath(FileUtils.cacheDir(), [`legado_import_${stamp}`]);
    try {
      const srcFile: fs.File = fs.openSync(uris[0], fs.OpenMode.READ_ONLY);
      const dstFile: fs.File = fs.openSync(zipPath,
        fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        const stat: fs.Stat = fs.statSync(srcFile.fd);
        if (stat.size > LEGADO_ZIP_MAX_BYTES) {
          throw new Error('备份包过大（上限 64MB）');
        }
        const buf: ArrayBuffer = new ArrayBuffer(stat.size);
        const readLen: number = fs.readSync(srcFile.fd, buf);
        if (readLen !== stat.size) {
          throw new Error('读取备份文件不完整');
        }
        fs.writeSync(dstFile.fd, buf.slice(0, readLen));
      } finally {
        fs.closeSync(dstFile);
        fs.closeSync(srcFile);
      }
      await FileUtils.deletePath(destDir, true);
      if (!await FileUtils.makeDirs(destDir)) {
        throw new Error('无法创建解压目录');
      }
      await zlib.decompressFile(zipPath, destDir, { keepTopLevelFolder: false });
      // fs.listFileSync(recursion=true) 在鸿蒙上返回带前导 '/' 的相对路径（如
      // "/bookshelf.json"），先规范化为真正相对路径，再判路径穿越与读文件。
      const rawRelFiles: string[] = fs.listFileSync(destDir, { recursion: true });
      const relFiles: string[] = [];
      for (let i = 0; i < rawRelFiles.length; i++) {
        let rel: string = rawRelFiles[i].replace(/\\/g, '/');
        while (rel.startsWith('/')) {
          rel = rel.substring(1);
        }
        if (rel.length === 0 || rel === '.' || rel === '..') {
          continue;
        }
        relFiles.push(rel);
      }
      if (relFiles.length > LEGADO_ZIP_MAX_FILES) {
        throw new Error('备份包文件过多（上限 200 个）');
      }
      let unpackedBytes: number = 0;
      for (let i = 0; i < relFiles.length; i++) {
        const relCheck: string = relFiles[i];
        if (relCheck.split('/').indexOf('..') >= 0) {
          throw new Error('备份包包含非法路径');
        }
        const fullCheck: string = FileUtils.getPath(destDir, [relCheck]);
        try {
          const stCheck: fs.Stat = fs.statSync(fullCheck);
          unpackedBytes += stCheck.size;
        } catch (ignore) {
          // 忽略单个 stat 失败，继续后续校验
        }
        if (unpackedBytes > LEGADO_ZIP_MAX_UNPACKED_BYTES) {
          throw new Error('备份包解压内容过大（上限 128MB）');
        }
      }
      const zipFiles: LegadoZipFile[] = [];
      for (let i = 0; i < relFiles.length; i++) {
        const rel: string = relFiles[i];
        if (!rel.toLowerCase().endsWith('.json')) {
          continue;
        }
        const full: string = FileUtils.getPath(destDir, [rel]);
        const text: string = await FileUtils.readText(full, 'utf-8');
        zipFiles.push(new LegadoZipFile(legadoZipBaseName(rel), text));
      }
      this.vm.previewLegadoZipFiles(zipFiles);
      if (this.vm.previewOk) {
        ToastHelper.short(`已读取 Legado 备份（${zipFiles.length} 个文件）`);
      } else {
        ToastHelper.short(this.vm.previewError.length > 0 ? this.vm.previewError : 'Legado 备份解析失败');
      }
    } catch (raw) {
      ToastHelper.short(`导入 Legado 备份失败：${raw}`);
    } finally {
      this.vm.busy = false;
      try {
        await FileUtils.deletePath(destDir, true);
      } catch (ignore) {
        // 清理失败不影响结果
      }
      try {
        fs.unlinkSync(zipPath);
      } catch (ignore) {
        // 清理失败不影响结果
      }
    }
  }

  /**
   * 从用户选的文件解析备份（替代手输沙箱路径）。
   *
   * 原来恢复要手输 `backup/legado_backup_….json` —— 那是应用沙箱内的路径，
   * 用户在文件管理器里看不到，也无从得知该输什么。
   */
  private pickBackupFile(): void {
    if (this.vm.busy) {
      return;
    }
    const opts: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    opts.maxSelectNumber = 1;
    opts.fileSuffixFilters = ['备份文件|.json'];
    const pickerInst: picker.DocumentViewPicker = new picker.DocumentViewPicker(getContext(this));
    pickerInst.select(opts).then((uris: string[]): void => {
      if (uris.length === 0) {
        return;
      }
      let text: string = '';
      try {
        const file: fs.File = fs.openSync(uris[0], fs.OpenMode.READ_ONLY);
        try {
          const stat: fs.Stat = fs.statSync(file.fd);
          const buf: ArrayBuffer = new ArrayBuffer(stat.size);
          const readLen: number = fs.readSync(file.fd, buf);
          const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
          text = decoder.decodeToString(new Uint8Array(buf.slice(0, readLen)));
        } finally {
          fs.closeSync(file);
        }
      } catch (raw) {
        ToastHelper.short(`读取文件失败：${raw}`);
        return;
      }
      // ViewModel 已有 previewText：直接吃文本，不用走 filePort
      this.vm.previewText(text);
      ToastHelper.short('已读取备份文件');
    }).catch((raw: ESObject): void => {
      ToastHelper.short(`选择文件失败：${raw}`);
    });
  }


  private doBackup(): void {
    this.syncBackupScope();
    this.beginProgress('正在准备备份…');
    this.vm.createBackup(Date.now(), (step: string): void => {
      this.progressText = step;
    }).then((): void => {
      this.endProgress();
      ToastHelper.short(this.vm.toastText.length > 0 ? this.vm.toastText : '备份完成');
    }).catch((raw: ESObject): void => {
      this.endProgress();
      ToastHelper.short('备份失败：' + `${raw}`);
    });
  }

  private doPickMode(index: number): void {
    this.mergeModeIndex = index;
    if (index === 0) {
      this.vm.setSourceMergeMode(BookSourceMergeMode.OVERWRITE);
    } else if (index === 1) {
      this.vm.setSourceMergeMode(BookSourceMergeMode.SKIP);
    } else {
      this.vm.setSourceMergeMode(BookSourceMergeMode.DUPLICATE);
    }
  }

  private doRestore(): void {
    this.showRestoreConfirm = false;
    this.beginProgress('正在恢复…');
    this.vm.restore((step: string): void => {
      this.progressText = step;
    }).then((): void => {
      this.endProgress();
      ToastHelper.short(this.vm.toastText.length > 0 ? this.vm.toastText : '恢复完成');
    }).catch((raw: ESObject): void => {
      this.endProgress();
      ToastHelper.short('恢复失败：' + `${raw}`);
    });
  }

  private modeLabel(index: number): string {
    if (index === 0) {
      return '覆盖';
    }
    if (index === 1) {
      return '跳过';
    }
    return '副本';
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  /**
   * 返回键：逐层关闭自绘弹窗，都关完了才交还系统。
   *
   * 自绘 Overlay 不进系统弹窗栈，不拦截的话按返回会直接退出当前页，
   * 用户看着像「取消了」，其实页面已经退了 —— 这是 33 个有弹窗的页面共同的坑。
   */
  onBackPress(): boolean {
    if (this.showRestoreConfirm) {
      this.showRestoreConfirm = false;
      return true;
    }
    return false;
  }

  build() {
    Stack() {
      Column() {
        // ── 标题栏 ──
        Row() {
          // 返回：规范「非一级页面必须有明确返回」；热区 44vp
          Button({ type: ButtonType.Circle }) {
            HIcon({ name: 'back', iconSize: 22, color: this.colors.onSurface })
          }
          .width(MD3_TOUCH_TARGET_MIN).height(MD3_TOUCH_TARGET_MIN)
          .backgroundColor(Color.Transparent)
          .accessibilityDescription('返回上一页')
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick((): void => { router.back(); })

          Text('备份与恢复').fontSize(20).fontWeight(FontWeight.Bold)
            .fontColor(ResourceColorTokens.font_primary(this.colors))
          Blank()
          Text(this.progressText.length > 0 ? `处理中 ${this.progressElapsed}s` : '')
            .fontSize(HMOS_FONT_BODY_M).fontColor(ResourceColorTokens.font_tertiary(this.colors))
        }
        .width('100%').height(HMOS_TITLE_BAR_HEIGHT).padding({ left: 8, right: HMOS_MARGIN_SIDE })
        // 沉浸光感（HarmonyOS 7）：顶部悬浮 ULTRA_THIN + 兜底底色
        .backgroundColor(ResourceColorTokens.comp_background_primary(this.colors))
        .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))

        // 操作进度：告诉用户在做什么、等了多少秒（短操作一闪而过，长操作不至于像卡死）
        if (this.progressText.length > 0) {
          Row() {
            LoadingProgress()
              .width(16)
              .height(16)
              .color(ResourceColorTokens.font_secondary(this.colors))
            Text(`${this.progressText}（已等待 ${this.progressElapsed} 秒）`)
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(ResourceColorTokens.font_secondary(this.colors))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ left: 6 })
              .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .padding({ left: 16, right: 16, bottom: 8 })
        }

        if (this.vm.errorText.length > 0) {
          Text(this.vm.errorText).fontSize(HMOS_FONT_BODY_M).fontColor(ResourceColorTokens.danger(this.colors))
            .width('100%').padding({ left: 16, right: 16, bottom: 8 })
        }

        Scroll() {
          Column() {
            // ── 备份卡 ──
            Column() {
              Text('备份').fontSize(HMOS_FONT_BODY_L).fontWeight(FontWeight.Medium)
                .fontColor(ResourceColorTokens.text1(this.colors))
              Text('采集书源 / 书架 / 分组 / 替换规则 / 书签 / 阅读记录 / RSS / 应用设置，序列化为 JSON。')
                .fontSize(HMOS_FONT_BODY_S).fontColor(ResourceColorTokens.text3(this.colors))
                .margin({ top: 4 }).lineHeight(17)

              // 备份范围：关掉的类别不进快照。放在按钮上方而不是藏进子页，
              // 是因为每次备份前用户才想得起来「这次不想带上书架」。
              Column({ space: 6 }) {
                this.scopeRow('书源', this.scopeSources)
                this.scopeRow('书架', this.scopeBooks)
                this.scopeRow('分组', this.scopeGroups)
                this.scopeRow('替换规则', this.scopeRules)
                this.scopeRow('书签', this.scopeBookmarks)
                this.scopeRow('阅读记录', this.scopeReadRecords)
                this.scopeRow('RSS 订阅', this.scopeRss)
                this.scopeRow('应用设置', this.scopeSettings)
              }
              .width('100%')
              .margin({ top: 10 })

              if (this.excludedScopeText().length > 0) {
                Text(this.excludedScopeText())
                  .fontSize(HMOS_FONT_BODY_S).fontColor(ResourceColorTokens.warn(this.colors))
                  .margin({ top: 6 })
              }

              Row() {
                Button('立即备份', { type: ButtonType.Normal })
                  .height(HMOS_TOUCH_TARGET_MIN).borderRadius(HMOS_RADIUS_BUTTON)
                  .layoutWeight(1)
                  .backgroundColor(ResourceColorTokens.brand(this.colors))
                  .fontColor(ResourceColorTokens.scrim(this.colors))
                  .enabled(!this.vm.busy)
                  .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                  .onClick((): void => { this.doBackup(); })
                Button('导出到文件', { type: ButtonType.Normal })
                  .height(HMOS_TOUCH_TARGET_MIN).borderRadius(HMOS_RADIUS_BUTTON)
                  .layoutWeight(1).margin({ left: 8 })
                  .backgroundColor(ResourceColorTokens.card_bg(this.colors))
                  .fontColor(ResourceColorTokens.brand(this.colors))
                  .enabled(!this.vm.busy)
                  .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                  .onClick((): void => { this.exportBackupToFile(); })
              }
              .width('100%')
              .margin({ top: 12 })
              Button('导出 Legado ZIP（安卓兼容）', { type: ButtonType.Normal })
                .height(HMOS_TOUCH_TARGET_MIN).borderRadius(HMOS_RADIUS_BUTTON).width('100%')
                .backgroundColor(ResourceColorTokens.card_bg(this.colors))
                .fontColor(ResourceColorTokens.brand(this.colors))
                .margin({ top: 8 })
                .enabled(!this.vm.busy)
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .onClick((): void => { this.exportLegadoZipToFile(); })
              Text('「导出到文件」会弹出系统文件选择器，位置由你自己定 —— 这样备份文件在文件管理器里能找到')
                .fontSize(HMOS_FONT_BODY_S).fontColor(ResourceColorTokens.text3(this.colors))
                .width('100%').margin({ top: 6 }).lineHeight(17)
              Text('Legado ZIP 含 bookshelf.json / bookSource.json 等 9 个 JSON，可直接给安卓 legado 恢复')
                .fontSize(HMOS_FONT_BODY_S).fontColor(ResourceColorTokens.text3(this.colors))
                .width('100%').margin({ top: 4 }).lineHeight(17)
              if (this.vm.lastSavedName.length > 0) {
                Text(`最近备份：${this.vm.lastSavedName}`).fontSize(HMOS_FONT_BODY_S)
                  .fontColor(ResourceColorTokens.text2(this.colors)).margin({ top: 8 })
                // 不给用户看 memory:// 这种内部地址 —— 它既不是文件也点不开，
                // 展示出来只会让人以为备份"已经存好了"。要文件就用「导出到文件」。
                Text('仅存在于应用内存中，退出应用即失效；要留文件请用「导出到文件」')
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(ResourceColorTokens.text3(this.colors))
                  .width('100%').margin({ top: 2 }).lineHeight(17)
              }
            }
            .width('100%').padding(16)
            .backgroundColor(ResourceColorTokens.card_bg(this.colors))
            .borderRadius(HMOS_RADIUS_CARD)

            // ── 恢复卡 ──
            Column() {
              Text('恢复').fontSize(HMOS_FONT_BODY_L).fontWeight(FontWeight.Medium)
                .fontColor(ResourceColorTokens.text1(this.colors))
              Text('选择本项目 .json 备份或安卓 Legado .zip 备份，先解析预览再恢复。')
                .fontSize(HMOS_FONT_BODY_S).fontColor(ResourceColorTokens.text3(this.colors))
                .margin({ top: 4 }).lineHeight(17)
              Button('选择备份文件…', { type: ButtonType.Normal })
                .height(HMOS_TOUCH_TARGET_MIN).borderRadius(HMOS_RADIUS_BUTTON).width('100%')
                .backgroundColor(ResourceColorTokens.brand(this.colors))
                .fontColor(ResourceColorTokens.scrim(this.colors))
                .margin({ top: 12 })
                .enabled(!this.vm.busy)
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .onClick((): void => { this.pickBackupFile(); })
              Button('导入 Legado ZIP…', { type: ButtonType.Normal })
                .height(HMOS_TOUCH_TARGET_MIN).borderRadius(HMOS_RADIUS_BUTTON).width('100%')
                .backgroundColor(ResourceColorTokens.card_bg(this.colors))
                .fontColor(ResourceColorTokens.brand(this.colors))
                .margin({ top: 8 })
                .enabled(!this.vm.busy)
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .onClick((): void => { this.pickLegadoZipFile(); })

              // 预览结果
              if (this.vm.previewOk) {
                Column() {
                  Row() {
                    Text(`版本 ${this.vm.previewVersion}`).fontSize(HMOS_FONT_BODY_M)
                      .fontColor(ResourceColorTokens.text2(this.colors))
                    Blank()
                    Text(this.vm.previewTime).fontSize(HMOS_FONT_BODY_M).fontColor(ResourceColorTokens.text2(this.colors))
                  }.width('100%')
                  Text(this.vm.previewDescribe).fontSize(HMOS_FONT_BODY_M)
                    .fontColor(ResourceColorTokens.text1(this.colors)).margin({ top: 6 })
                  if (this.vm.previewError.length > 0) {
                    Text(this.vm.previewError).fontSize(HMOS_FONT_BODY_S)
                      .fontColor(ResourceColorTokens.warn(this.colors)).margin({ top: 6 })
                  }
                }
                .width('100%').padding(12).margin({ top: 10 })
                .backgroundColor(ResourceColorTokens.fill(this.colors))
                .borderRadius(HMOS_RADIUS_SMALL)
              } else if (this.vm.previewError.length > 0) {
                Text(this.vm.previewError).fontSize(HMOS_FONT_BODY_S)
                  .fontColor(ResourceColorTokens.danger(this.colors)).margin({ top: 8 })
              }

              // 冲突策略
              Text('书源冲突策略').fontSize(HMOS_FONT_BODY_M).fontWeight(FontWeight.Medium)
                .fontColor(ResourceColorTokens.text1(this.colors)).margin({ top: 14 })
              Row({ space: 8 }) {
                ForEach([0, 1, 2], (index: number) => {
                  Button(this.modeLabel(index), { type: ButtonType.Normal })
                    .height(36).layoutWeight(1).borderRadius(HMOS_RADIUS_BUTTON)
                    .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                    .backgroundColor(index === this.mergeModeIndex
                      ? ResourceColorTokens.brand(this.colors) : ResourceColorTokens.fill(this.colors))
                    .fontColor(index === this.mergeModeIndex
                      ? ResourceColorTokens.scrim(this.colors) : ResourceColorTokens.text2(this.colors))
                    .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                    .onClick((): void => { this.doPickMode(index); })
                }, (index: number): string => String(index))
              }.width('100%').margin({ top: 8 })
              Text(this.vm.sourceMergeModeLabel() + '；书籍按 bookUrl 覆盖；规则按 id 恢复。')
                .fontSize(HMOS_FONT_BODY_S).fontColor(ResourceColorTokens.text3(this.colors)).margin({ top: 6 })

              Button('恢复到设备', { type: ButtonType.Normal })
                .height(44).borderRadius(HMOS_RADIUS_BUTTON).width('100%')
                .backgroundColor(ResourceColorTokens.warn_bg(this.colors))
                .fontColor(ResourceColorTokens.warn(this.colors))
                .margin({ top: 12 })
                .enabled(this.vm.canRestore() && !this.vm.busy)
                .opacity(this.vm.canRestore() && !this.vm.busy ? 1 : 0.4)
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .onClick((): void => { this.showRestoreConfirm = true; })
            }
            .width('100%').padding(16).margin({ top: 12 })
            .backgroundColor(ResourceColorTokens.card_bg(this.colors))
            .borderRadius(HMOS_RADIUS_CARD)

            // ── 恢复结果 ──
            if (this.vm.summary !== null) {
              Column() {
                Text('恢复结果').fontSize(HMOS_FONT_BODY_L).fontWeight(FontWeight.Medium)
                  .fontColor(ResourceColorTokens.text1(this.colors))
                Text(this.vm.summary.text()).fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.vm.summary.isEmpty()
                    ? ResourceColorTokens.text3(this.colors) : ResourceColorTokens.success(this.colors))
                  .margin({ top: 6 })
              }
              .width('100%').padding(16).margin({ top: 12 })
              .alignItems(HorizontalAlign.Start)
              .backgroundColor(ResourceColorTokens.card_bg(this.colors))
              .borderRadius(HMOS_RADIUS_CARD)
            }

            // ── WebDAV 云备份卡 ──
            Column() {
              Text('WebDAV 云备份').fontSize(HMOS_FONT_BODY_L).fontWeight(FontWeight.Medium)
                .fontColor(ResourceColorTokens.text1(this.colors))
              if (this.vm.wdLastError.length > 0) {
                Text(this.vm.wdLastError).fontSize(HMOS_FONT_BODY_S).fontColor(ResourceColorTokens.danger(this.colors))
                  .margin({ top: 4 })
              }
              TextInput({ text: this.vm.wdBaseUrl, placeholder: 'https://dav.example.com/dav' })
                .height(40).margin({ top: 8 })
                .onChange((value: string): void => { this.vm.wdBaseUrl = value; })
              Row({ space: 8 }) {
                TextInput({ text: this.vm.wdUsername, placeholder: '账号' })
                  .height(40).layoutWeight(1)
                  .onChange((value: string): void => { this.vm.wdUsername = value; })
                TextInput({ text: this.vm.wdPassword, placeholder: '密码' })
                  .type(this.wdPasswordVisible ? InputType.Normal : InputType.Password)
                  .height(40).layoutWeight(1)
                  .onChange((value: string): void => { this.vm.wdPassword = value; })
                // 密码可见切换：坚果云等会生成一长串应用密码，看不见根本没法核对
                Text(this.wdPasswordVisible ? '隐藏' : '显示')
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(ResourceColorTokens.brand(this.colors))
                  .height(40)
                  .padding({ left: 10, right: 10 })
                  .textAlign(TextAlign.Center)
                  .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .onClick((): void => { this.wdPasswordVisible = !this.wdPasswordVisible; })
              }.width('100%').margin({ top: 8 })
              TextInput({ text: this.vm.wdRemoteDir, placeholder: '远端目录（默认 backup）' })
                .height(40).margin({ top: 8 })
                .onChange((value: string): void => { this.vm.wdRemoteDir = value; })
              TextInput({ text: this.vm.wdDeviceName, placeholder: '设备名（可选，多设备同目录时区分）' })
                .height(40).margin({ top: 8 })
                .onChange((value: string): void => { this.vm.wdDeviceName = value; })

              Row({ space: 8 }) {
                Button('测试连接', { type: ButtonType.Normal })
                  .height(40).layoutWeight(1).borderRadius(HMOS_RADIUS_BUTTON)
                  .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .backgroundColor(ResourceColorTokens.fill(this.colors))
                  .fontColor(ResourceColorTokens.text1(this.colors))
                  .enabled(!this.vm.busy)
                  .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                  .onClick((): void => { this.runWebDavCheck(); })
                Button('保存设置', { type: ButtonType.Normal })
                  .height(40).layoutWeight(1).borderRadius(HMOS_RADIUS_BUTTON)
                  .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .backgroundColor(ResourceColorTokens.fill(this.colors))
                  .fontColor(ResourceColorTokens.text1(this.colors))
                  .enabled(!this.vm.busy)
                  .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                  .onClick((): void => { this.doSaveWebDavPrefs(); })
                Button('上传备份', { type: ButtonType.Normal })
                  .height(40).layoutWeight(1).borderRadius(HMOS_RADIUS_BUTTON)
                  .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .backgroundColor(ResourceColorTokens.brand(this.colors))
                  .fontColor(ResourceColorTokens.scrim(this.colors))
                  .enabled(!this.vm.busy)
                  .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                  .onClick((): void => {
                    this.syncBackupScope();
                    this.beginProgress('正在准备上传…');
                    this.vm.webDavBackup(Date.now(), (step: string): void => {
                      this.progressText = step;
                    }).then((): void => {
                      this.endProgress();
                    }).catch((): void => {
                      this.endProgress();
                    });
                    ToastHelper.short(this.vm.toastText.length > 0
                      ? this.vm.toastText : '上传中…');
                  })
              }
              .width('100%').margin({ top: 10 })

              if (this.vm.wdCheckMessage.length > 0) {
                Text(this.vm.wdCheckMessage).fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.vm.wdChecked ? ResourceColorTokens.success(this.colors) : ResourceColorTokens.warn(this.colors))
                  .margin({ top: 6 })
              }

              if (this.vm.wdBackups.length > 0) {
                Text('远端备份（点击拉取预览，确认后在上面的恢复卡里执行）')
                  .fontSize(HMOS_FONT_BODY_S).fontColor(ResourceColorTokens.text3(this.colors)).margin({ top: 8 })
                ForEach(this.vm.wdBackups, (entry: WebDavEntry) => {
                  Row() {
                    Text(entry.name).fontSize(HMOS_FONT_BODY_M).fontColor(ResourceColorTokens.text1(this.colors))
                      .layoutWeight(1).maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(formatBackupTime(entry.lastModified)).fontSize(HMOS_FONT_BODY_S)
                      .fontColor(ResourceColorTokens.text3(this.colors))
                  }
                  .width('100%').padding({ top: 8, bottom: 8 })
                  .onClick((): void => {
                    this.beginProgress('正在下载远端备份…');
                    this.vm.webDavPullPreview(entry.name, (step: string): void => {
                      this.progressText = step;
                    }).then((): void => {
                      this.endProgress();
                    }).catch((): void => {
                      this.endProgress();
                    });
                    ToastHelper.short(this.vm.previewOk ? '已拉取预览' : '拉取中…');
                  })
                  .hoverEffect(HoverEffect.Highlight)
                }, (entry: WebDavEntry): string => entry.name)
              }

              // ── 自动备份设置 ──
              Row() {
                Text('自动备份').fontSize(HMOS_FONT_BODY_M).fontWeight(FontWeight.Medium)
                  .fontColor(ResourceColorTokens.text1(this.colors))
                Toggle({ type: ToggleType.Switch, isOn: this.autoOn })
                  .selectedColor(switchSelectedColor(this.colors))
                  .switchPointColor(switchPointColor(this.colors))
                  .switchStyle(switchStyleFor(this.colors))
                  .onChange((v: boolean): void => {
                    this.autoOn = v;
                    const ctx = getContext(this) as common.UIAbilityContext;
                    AutoBackupService.setOn(ctx, PREF_AUTO_BACKUP_ON, v);
                  })
              }
              .width('100%').margin({ top: 14 })
              if (this.autoOn) {
                Row() {
                  Text('退出 App 时自动备份').fontSize(HMOS_FONT_BODY_S).fontColor(ResourceColorTokens.text2(this.colors))
                    .layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.autoOnExit })
                    .selectedColor(switchSelectedColor(this.colors))
                    .switchPointColor(switchPointColor(this.colors))
                    .switchStyle(switchStyleFor(this.colors))
                    .onChange((v: boolean): void => {
                      this.autoOnExit = v;
                      const ctx = getContext(this) as common.UIAbilityContext;
                      AutoBackupService.setOn(ctx, PREF_AUTO_ON_EXIT, v);
                    })
                }
                .width('100%').margin({ top: 6 })
                Row() {
                  Text('退出阅读页时自动备份').fontSize(HMOS_FONT_BODY_S).fontColor(ResourceColorTokens.text2(this.colors))
                    .layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.autoOnReadExit })
                    .selectedColor(switchSelectedColor(this.colors))
                    .switchPointColor(switchPointColor(this.colors))
                    .switchStyle(switchStyleFor(this.colors))
                    .onChange((v: boolean): void => {
                      this.autoOnReadExit = v;
                      const ctx = getContext(this) as common.UIAbilityContext;
                      AutoBackupService.setOn(ctx, PREF_AUTO_ON_READ_EXIT, v);
                    })
                }
                .width('100%').margin({ top: 6 })
                Text('距上次备份满 24 小时才触发；同一天已上传过则跳过。需先保存 WebDAV 设置。')
                  .fontSize(HMOS_FONT_BODY_S).fontColor(ResourceColorTokens.text3(this.colors)).margin({ top: 6 })
              }
              // ── 同步管理入口（进度 / 划线 / 设备清单，复用本页 WebDAV 配置） ──
              Row() {
                Text('同步管理（进度 / 划线 / 设备清单）')
                  .fontSize(HMOS_FONT_BODY_S).fontColor(ResourceColorTokens.text1(this.colors))
                  .layoutWeight(1)
                Text('进入 >').fontSize(HMOS_FONT_BODY_S).fontColor(ResourceColorTokens.text2(this.colors))
              }
              .width('100%')
              .height(MD3_TOUCH_TARGET_MIN)
              .margin({ top: 8 })
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
              .onClick((): void => { router.pushUrl({ url: 'pages/SyncPage' }); })
            }
            .width('100%').padding(16).margin({ top: 12 })
            .backgroundColor(ResourceColorTokens.card_bg(this.colors))
            .borderRadius(HMOS_RADIUS_CARD)

            // ── 说明 ──
            Text('分组恢复一期不落库（无分组表 DAO），数量会在预览与结果中如实标注。WebDAV 的地址 / 账号 / 密码 / 远端目录 / 设备名都会保存，下次进入自动填好。密码存在应用私有目录内，界面以圆点遮码显示，不写日志、不随备份导出。')
              .fontSize(HMOS_FONT_BODY_S).fontColor(ResourceColorTokens.text3(this.colors))
              .width('100%').margin({ top: 16 }).lineHeight(18)
          }
          .width('100%').padding({ left: 16, right: 16, bottom: 24 })
        }
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
      }
      .width('100%').height('100%')
      .backgroundColor(ResourceColorTokens.page_bg(this.colors))
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })

      // ── 恢复二次确认（遮罩层） ──
      if (this.showRestoreConfirm) {
        BottomSheet({
          show: true,
          title: '确认恢复',
          sheetHeight: CONFIRM_RESTORE_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          // 显式传响应式色板：外壳标题/关闭图标/兜底底色与 confirmRestoreSheetContent 同源
          colors: this.colors,
          onClose: (): void => {
            this.showRestoreConfirm = false;
          },
        }) {
          this.confirmRestoreSheetContent()
        }
      }
    }
    .width('100%').height('100%')
  }

  /** 恢复确认弹窗（页面内 Stack 遮罩） */
  /**
   * 备份范围的一行：标签 + 勾选框。
   *
   * 只挂 Checkbox.onChange，**不在外层 Row 上再加 onClick** —— 两者都会触发，
   * 点一次方块等于取反两次，表现为「点了没反应」。
   * 也用 onChange 传回来的新值而不是自己取反，避免和 Checkbox 内部状态打架。
   */
  @Builder
  scopeRow(label: string, checked: boolean) {
    Row() {
      Text(label)
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(ResourceColorTokens.text1(this.colors))
        .layoutWeight(1)
      Checkbox({ name: label })
        .select(checked)
        .selectedColor(ResourceColorTokens.brand(this.colors))
        .width(20)
        .height(20)
        .onChange((value: boolean): void => {
          this.setScope(label, value);
        })
    }
    .width('100%')
    .height(32)
  }
  /* ── confirmRestoreSheetContent（系统半模态承载：遮罩/动画/关闭/材质/安全区由框架负责）── */
  @Builder
  confirmRestoreSheetContent() {
    Text(`${this.vm.previewDescribe}\n书源冲突策略：${this.vm.sourceMergeModeLabel()}。`
      + '同名书源/书籍将被覆盖，此操作不可撤销。')
      .fontSize(HMOS_FONT_BODY_M).fontColor(ResourceColorTokens.text2(this.colors))
      .margin({ bottom: 16 }).lineHeight(20)
    Row() {
      Text('取消')
        .fontSize(HMOS_FONT_BODY_L).fontColor(ResourceColorTokens.brand(this.colors))
        .height(MD3_TOUCH_TARGET_MIN).layoutWeight(1)
        .textAlign(TextAlign.Center)
        .backgroundColor(ResourceColorTokens.fill(this.colors))
        .borderRadius(MD3_TOUCH_TARGET_MIN / 2)
        .onClick((): void => { this.showRestoreConfirm = false; })
      Text('恢复')
        .fontSize(HMOS_FONT_BODY_L).fontColor(ResourceColorTokens.scrim(this.colors))
        .height(MD3_TOUCH_TARGET_MIN).layoutWeight(1)
        .textAlign(TextAlign.Center)
        .backgroundColor(ResourceColorTokens.warn(this.colors))
        .borderRadius(MD3_TOUCH_TARGET_MIN / 2)
        .margin({ left: 12 })
        .onClick((): void => { this.doRestore(); })
    }.width('100%')
  }
    }
