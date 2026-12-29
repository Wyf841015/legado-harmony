/**
 * WebDAV 书库（多源 + HUKS 加密保存密码）。
 *
 * 交互对齐 OPDS 书库：
 *   1. 源列表态：右上「+」添加源，点源进入目录，支持编辑与二次确认删除；
 *   2. 添加/编辑表单：源名称、地址、账号、密码、书库目录、「加密保存密码」开关、
 *      一键带入备份账号；
 *   3. 目录态：解密密码到内存后列目录，可进入子目录 / 返回上一级，只把书籍扩展名
 *      标成可导入；点文件 → 二进制下载到沙箱 books/ → 解析目录 → 入书架 →
 *      本页直接「阅读」打开（等价于本地书 origin='loc_book' + BOOK_TYPE_LOCAL）。
 *
 * 密码安全口径：
 *   · 勾选「加密保存密码」时，由 SecretVault 调用 HUKS 设备级 AES 密钥加密，
 *     Preferences 只落 `base64(IV)|base64(cipher)` 密文，不出现明文密码；
 *   · 不勾选时密码只进内存，不入 Preferences；
 *   · 点源进入时解密到仅存本页内存的变量，用于 WebDAV 请求。
 */
import { TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { HIcon } from '../ui/HarmonyIcon';
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import fs from '@ohos.file.fs';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { BookRepository } from '../data/repository/BookRepository';
import { WebDavClient, WebDavConfig, WebDavEntry, WebDavBinaryResult } from '../backup/BackupManager';
import {
  RemoteEntryRow, sortEntries, joinDir, parentDir, baseNameOf, normalizeDir
} from '../viewmodel/RemoteBookViewModel';
import { WebDavSource, WebDavSourceStore } from '../net/WebDavSourceStore';
import { encryptSecret } from '../utils/SecretVault';
import { AppPrefs } from '../utils/AppPrefs';
import { FileUtils } from '../utils/FileUtils';
import { LocalBookLoader, LocalBookTocResult } from '../book/LocalBookLoader';
import { coverWithDouban } from '../core/bookmeta/DoubanBookMeta';
import { Book, BOOK_LOCAL_TAG, BOOK_TYPE_TEXT, BOOK_TYPE_IMAGE, BOOK_TYPE_LOCAL } from '../core/Book';
import { BookChapter } from '../core/BookChapter';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_L,
  HMOS_FONT_CAPTION_M, HMOS_FONT_SUBTITLE_L, HMOS_FONT_TITLE_S, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_MARGIN_SIDE, HMOS_RADIUS_CARD, HMOS_RADIUS_FULL, HMOS_RADIUS_TAG,
  HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const LOCAL_BOOK_DIR_NAME: string = 'books';
/** 备份页保存的连接信息（仅用于「带入备份账号」） */
const PREF_WD_BASE_URL: string = 'webdavBaseUrl';
const PREF_WD_USERNAME: string = 'webdavUsername';
const PREF_WD_BACKUP_PASSWORD: string = 'webdavPassword';
const CHUNK_WRITE_BYTES: number = 1024 * 1024;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct RemoteBookPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  // ── 源列表态 ──
  @State private sources: WebDavSource[] = [];
  @State private showAddSource: boolean = false;
  @State private editingId: string = '';
  @State private pendingDeleteId: string = '';
  @State private newName: string = '';
  @State private newUrl: string = '';
  @State private newUsername: string = '';
  @State private newPassword: string = '';
  @State private newDir: string = 'books';
  @State private savePassword: boolean = true;

  // ── 目录态 ──
  @State private activeSource: WebDavSource | null = null;
  @State private activePassword: string = '';
  @State private dir: string = '';
  @State private rows: RemoteEntryRow[] = [];
  @State private loading: boolean = false;
  @State private errorText: string = '';
  @State private connected: boolean = false;
  @State private importing: string = '';
  /** 已入库的本地路径（用整体替换数组触发 UI 刷新） */
  @State private importedPaths: string[] = [];

  private repo: BookRepository | null = null;
  /** 首次显示紧跟 aboutToAppear，跳过一次，避免开页查两遍源 */
  private firstShowHandled: boolean = false;

  /** 从子页返回时刷新源列表（与 aboutToAppear 同一条链路） */
  onPageShow(): void {
    if (!this.firstShowHandled) {
      this.firstShowHandled = true;
      return;
    }
    void this.loadSources();
  }

  aboutToAppear(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    if (!FileUtils.isInited()) {
      FileUtils.initWithContext(ctx as common.Context);
    }
    void this.loadSources();
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.repo = new BookRepository(store);
    }).catch((e: Error) => {
      this.errorText = `数据库未就绪：${e.message}`;
    });
  }

  /** 加载多源；首次无源时展开表单并预填备份页地址/账号 */
  private async loadSources(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const list: WebDavSource[] = await WebDavSourceStore.load(ctx);
      this.sources = list;
      if (list.length === 0 && this.activeSource === null) {
        this.showAddSource = true;
        if (this.newUrl.length === 0) {
          this.newUrl = await AppPrefs.getString(ctx, PREF_WD_BASE_URL, '');
          this.newUsername = await AppPrefs.getString(ctx, PREF_WD_USERNAME, '');
        }
      }
    } catch (e) {
      this.sources = [];
    }
  }

  /** 打开「添加源」表单 */
  private openAddForm(): void {
    this.editingId = '';
    this.newName = '';
    this.newUrl = '';
    this.newUsername = '';
    this.newPassword = '';
    this.newDir = 'books';
    this.savePassword = true;
    this.showAddSource = true;
  }

  /** 打开「编辑源」表单（密码留空 = 沿用原加密密码） */
  private openEditForm(src: WebDavSource): void {
    this.editingId = src.id;
    this.newName = src.name;
    this.newUrl = src.url;
    this.newUsername = src.username;
    this.newPassword = '';
    this.newDir = src.dir;
    this.savePassword = src.hasSavedPassword();
    this.showAddSource = true;
  }

  /** 保存源：密码按开关经 HUKS 加密后写入 pwdEnc，绝不落明文 */
  private async saveSource(): Promise<void> {
    const name: string = this.newName.trim();
    const url: string = this.newUrl.trim();
    const username: string = this.newUsername.trim();
    const dir: string = normalizeDir(this.newDir);
    if (name.length === 0 || url.length === 0) {
      ToastHelper.short('请填源名称和地址');
      return;
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      ToastHelper.short('地址需以 http:// 或 https:// 开头');
      return;
    }
    let pwdEnc: string = '';
    if (this.newPassword.length > 0) {
      if (this.savePassword) {
        try {
          pwdEnc = await encryptSecret(this.newPassword);
        } catch (e) {
          ToastHelper.short('密码加密失败，请稍后重试');
          return;
        }
      }
    } else if (this.editingId.length > 0 && this.savePassword) {
      // 编辑源时密码留空 = 沿用原加密密码
      const old: WebDavSource | undefined = this.sources.find(
        (s: WebDavSource): boolean => s.id === this.editingId);
      if (old !== undefined) {
        pwdEnc = old.pwdEnc;
      }
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    const src: WebDavSource = new WebDavSource(name, url, username, dir, pwdEnc);
    // 编辑改了地址或账号 → 稳定键变化，先删旧键避免残留两份
    if (this.editingId.length > 0 && this.editingId !== src.id) {
      await WebDavSourceStore.remove(ctx, this.editingId);
    }
    this.sources = await WebDavSourceStore.upsert(ctx, src);
    this.showAddSource = false;
    this.editingId = '';
    this.newPassword = '';
    ToastHelper.short(pwdEnc.length > 0
      ? `已保存源「${name}」（密码已加密）` : `已保存源「${name}」（未保存密码）`);
  }

  /** 删除源（二次确认：第一次点只标记，第二次点才真删） */
  private async removeSource(src: WebDavSource): Promise<void> {
    if (this.pendingDeleteId !== src.id) {
      this.pendingDeleteId = src.id;
      ToastHelper.short('再点一次「确认删除」以删除该源');
      return;
    }
    this.pendingDeleteId = '';
    const ctx = getContext(this) as common.UIAbilityContext;
    this.sources = await WebDavSourceStore.remove(ctx, src.id);
    if (this.sources.length === 0) {
      this.showAddSource = true;
    }
    ToastHelper.short(`已删除源「${src.name}」`);
  }

  /** 一键带入「备份与恢复」里已保存的 WebDAV 账号到表单（密码仅进表单内存） */
  private async applyBackupAccount(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    const url: string = await AppPrefs.getString(ctx, PREF_WD_BASE_URL, '');
    const user: string = await AppPrefs.getString(ctx, PREF_WD_USERNAME, '');
    const pwd: string = await AppPrefs.getString(ctx, PREF_WD_BACKUP_PASSWORD, '');
    if (url.length === 0) {
      ToastHelper.short('备份设置里还没有 WebDAV 账号');
      return;
    }
    this.newUrl = url;
    this.newUsername = user;
    this.newPassword = pwd;
    if (this.newName.trim().length === 0) {
      this.newName = '备份网盘';
    }
    this.showAddSource = true;
    ToastHelper.short(pwd.length > 0
      ? '已带入备份账号与密码，勾选「加密保存密码」即可保存为源' : '已带入地址与账号，请补密码');
  }

  /** 点源进入目录：HUKS 解密密码到内存 */
  private async openSource(src: WebDavSource): Promise<void> {
    const pwd: string = await WebDavSourceStore.passwordOf(src);
    this.activeSource = src;
    this.activePassword = pwd;
    this.dir = normalizeDir(src.dir);
    this.connected = false;
    this.rows = [];
    this.importedPaths = [];
    this.errorText = '';
    this.pendingDeleteId = '';
    this.showAddSource = false;
    await this.loadDir();
  }

  /** 返回源列表 */
  private backToSources(): void {
    this.activeSource = null;
    this.activePassword = '';
    this.connected = false;
    this.rows = [];
    this.errorText = '';
    this.importedPaths = [];
    void this.loadSources();
  }

  /** 远端文件名 → 沙箱 books/ 下的落地路径（清洗非法字符，防路径穿越） */
  private localPathOf(fileName: string): string {
    const safe: string = fileName.replace(/[\\/:*?"<>|]/g, '_').replace(/^\.+/, '');
    return `${FileUtils.filesDir()}/${LOCAL_BOOK_DIR_NAME}/${safe}`;
  }

  /** 当前目录里哪些书已在书架，用来显示「阅读」按钮 */
  private async refreshImported(): Promise<void> {
    if (this.repo === null) {
      return;
    }
    const paths: string[] = [];
    for (let i = 0; i < this.rows.length; i++) {
      const row: RemoteEntryRow = this.rows[i];
      if (!row.importable) {
        continue;
      }
      try {
        const exist: Book | null = await this.repo.getBook(this.localPathOf(row.name));
        if (exist !== null) {
          paths.push(this.localPathOf(row.name));
        }
      } catch (e) {
        // 单本查询失败不影响目录浏览
      }
    }
    this.importedPaths = paths;
  }

  /** 直接打开已导入的书阅读 */
  private openReader(row: RemoteEntryRow): void {
    router.pushUrl({
      url: 'pages/ReaderPage',
      params: { bookUrl: this.localPathOf(row.name) }
    }).catch((e: Error): void => {
      ToastHelper.short(`打开阅读失败：${e.message}`);
    });
  }

  private client(): WebDavClient {
    const cfg: WebDavConfig = new WebDavConfig();
    cfg.baseUrl = this.activeSource !== null ? this.activeSource.url.trim() : '';
    cfg.username = this.activeSource !== null ? this.activeSource.username.trim() : '';
    cfg.password = this.activePassword;
    cfg.remoteDir = '';
    return new WebDavClient(cfg);
  }

  /** 列当前目录 */
  private async loadDir(): Promise<void> {
    if (this.loading) {
      return;
    }
    if (this.activeSource === null) {
      return;
    }
    if (this.activeSource.url.trim().length === 0) {
      this.errorText = '请先填写 WebDAV 地址';
      return;
    }
    this.loading = true;
    this.errorText = '';
    try {
      const client: WebDavClient = this.client();
      const entries: WebDavEntry[] = await client.list(this.dir);
      const rows: RemoteEntryRow[] = [];
      for (let i = 0; i < entries.length; i++) {
        const e: WebDavEntry = entries[i];
        // PROPFIND 也会返回自身目录，跳过同名空项
        if (e.name.length === 0) {
          continue;
        }
        rows.push(new RemoteEntryRow(e.name, joinDir(this.dir, e.name), e.isDir, e.size));
      }
      this.rows = sortEntries(rows);
      this.connected = true;
      void this.refreshImported();
    } catch (raw) {
      this.errorText = `列目录失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
      this.rows = [];
    } finally {
      this.loading = false;
    }
  }

  /** 下载 + 解析 + 入书架 */
  private async importFile(row: RemoteEntryRow): Promise<void> {
    if (this.repo === null) {
      ToastHelper.short('数据库还没就绪');
      return;
    }
    if (this.importing.length > 0) {
      return;
    }
    this.importing = row.name;
    try {
      const client: WebDavClient = this.client();
      const resp: WebDavBinaryResult = await client.downloadBytes(row.path);
      if (!resp.ok || resp.bytes === null) {
        ToastHelper.short(resp.message.length > 0 ? resp.message : '下载失败');
        return;
      }
      // 写进沙箱 books/（重名覆盖）
      const dirPath: string = `${FileUtils.filesDir()}/${LOCAL_BOOK_DIR_NAME}`;
      if (!fs.accessSync(dirPath)) {
        fs.mkdirSync(dirPath);
      }
      const target: string = this.localPathOf(row.name);
      if (fs.accessSync(target)) {
        fs.unlinkSync(target);
      }
      const file = fs.openSync(target, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
      try {
        // 大文件（EPUB/PDF 数十 MB）分块写，每块用独立 ArrayBuffer，
        // 规避鸿蒙 fs.writeSync 对大 Uint8Array 视图报 Invalid argument 的问题。
        const bytes: Uint8Array = new Uint8Array(resp.bytes);
        let written: number = 0;
        while (written < bytes.length) {
          const end: number = Math.min(written + CHUNK_WRITE_BYTES, bytes.length);
          const chunk: Uint8Array = bytes.subarray(written, end);
          const buf: ArrayBuffer = chunk.buffer.slice(chunk.byteOffset,
            chunk.byteOffset + chunk.byteLength) as ArrayBuffer;
          fs.writeSync(file.fd, buf);
          written = end;
        }
      } finally {
        fs.closeSync(file);
      }

      // 解析目录 + 入库（与本地导入同一套）
      const toc: LocalBookTocResult = await LocalBookLoader.loadToc(target);
      if (toc.chapters.length === 0) {
        ToastHelper.short(toc.error.length > 0 ? toc.error : '没有解析到章节');
        return;
      }
      const book: Book = new Book();
      book.bookUrl = target;
      book.name = toc.title.length > 0 ? toc.title : baseNameOf(row.name);
      book.author = toc.author;
      book.origin = BOOK_LOCAL_TAG;
      book.originName = '本地';
      // 必须或上 BOOK_TYPE_LOCAL：否则 isLocal() 判不出本地书，阅读时会去找书源取正文 → 一片空白
      book.type = (toc.imageBook ? BOOK_TYPE_IMAGE : BOOK_TYPE_TEXT) | BOOK_TYPE_LOCAL;
      book.charset = toc.charset;
      book.intro = toc.intro;
      // 本地/远程书同一口径：包内封面优先，没有就按书名查豆瓣
      book.coverUrl = await coverWithDouban(book.name, toc.coverPath);
      book.totalChapterNum = toc.chapters.length;
      book.latestChapterTitle = toc.chapters[toc.chapters.length - 1].title;
      book.canUpdate = false;
      book.latestChapterTime = Date.now();
      book.order = 0;
      const chapters: BookChapter[] = toc.chapters;
      await this.repo.addBook(book, chapters);
      if (this.importedPaths.indexOf(target) < 0) {
        this.importedPaths = this.importedPaths.concat([target]);
      }
      ToastHelper.short(`已导入《${book.name}》，点「阅读」即可打开`);
    } catch (raw) {
      ToastHelper.short(`导入失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    } finally {
      this.importing = '';
    }
  }

  /** 标题栏右侧：源列表态显示「+」，目录态显示刷新 */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      if (this.activeSource === null) {
        Stack() {
          HIcon({ name: 'add', iconSize: 22, color: this.colors.onSurface })
        }
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .accessibilityDescription('添加 WebDAV 源')
          .onClick((): void => { this.openAddForm(); })
          .hoverEffect(HoverEffect.Highlight)
      } else if (this.connected) {
        Stack() {
          if (this.loading) {
            LoadingProgress()
              .width(20)
              .height(20)
              .color(this.colors.primary)
          } else {
            HIcon({ name: 'refresh', iconSize: 22, color: this.colors.onSurface })
          }
        }
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .accessibilityDescription('刷新')
          .onClick((): void => { this.loadDir(); })
          .hoverEffect(HoverEffect.Highlight)
      }
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  /** 添加 / 编辑源表单 */
  @Builder
  sourceForm() {
    Column() {
      Row() {
        Text(this.editingId.length > 0 ? '编辑 WebDAV 源' : '添加 WebDAV 源')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        Text('密码 HUKS 加密')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 8 })

      Button('带入备份账号')
        .buttonStyle(ButtonStyleMode.NORMAL)
        .fontSize(HMOS_FONT_CAPTION_M)
        .height(HMOS_TOUCH_TARGET_MIN)
        .margin({ bottom: 8 })
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .onClick((): void => { void this.applyBackupAccount(); })

      TextInput({ text: this.newName, placeholder: '源名称（如 坚果云书库）' })
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_S)
        .onChange((v: string): void => { this.newName = v; })
      TextInput({ text: this.newUrl, placeholder: 'https://dav.example.com/dav' })
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_S)
        .margin({ top: 8 })
        .onChange((v: string): void => { this.newUrl = v; })
      TextInput({ text: this.newUsername, placeholder: '账号' })
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_S)
        .margin({ top: 8 })
        .onChange((v: string): void => { this.newUsername = v; })
      TextInput({ text: this.newPassword,
        placeholder: this.editingId.length > 0 ? '密码（留空=沿用原密码）' : '密码' })
        .type(InputType.Password)
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_S)
        .margin({ top: 8 })
        .onChange((v: string): void => { this.newPassword = v; })
      TextInput({ text: this.newDir, placeholder: '书库目录（留空=根目录，默认 books）' })
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_S)
        .margin({ top: 8 })
        .onChange((v: string): void => { this.newDir = normalizeDir(v); })

      Row() {
        Column() {
          Text('加密保存密码')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
          Text('保存在系统安全存储中，不落明文')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: this.savePassword })
          .selectedColor(switchSelectedColor(this.colors))
          .switchPointColor(switchPointColor(this.colors))
          .switchStyle(switchStyleFor(this.colors))
          .onChange((v: boolean): void => { this.savePassword = v; })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 10 })

      Row() {
        Button('取消')
          .buttonStyle(ButtonStyleMode.NORMAL)
          .height(HMOS_TOUCH_TARGET_MIN)
          .layoutWeight(1)
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick((): void => {
            this.showAddSource = false;
            this.editingId = '';
            this.newPassword = '';
          })
        Button(this.editingId.length > 0 ? '保存修改' : '保存源')
          .buttonStyle(ButtonStyleMode.EMPHASIZED)
          .height(HMOS_TOUCH_TARGET_MIN)
          .layoutWeight(1)
          .margin({ left: 8 })
          .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .onClick((): void => { void this.saveSource(); })
      }
      .width('100%')
      .margin({ top: 10 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(HorizontalAlign.Start)
  }

  /** 单条 WebDAV 源 */
  @Builder
  sourceRow(src: WebDavSource) {
    Row({ space: 8 }) {
      Row({ space: 10 }) {
        Stack() {
          HIcon({ name: 'cloud', iconSize: 20, color: this.colors.primary })
        }
        .width(36)
        .height(36)
        .borderRadius(HMOS_RADIUS_FULL)
        .backgroundColor(this.colors.surfaceContainerHigh)

        Column({ space: 3 }) {
          Text(src.name)
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(src.url)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(`${src.username.length > 0 ? src.username : '匿名'} · ${src.dir.length > 0 ? '/' + src.dir : '/'} · ${src.hasSavedPassword() ? '密码已加密' : '未保存密码'}`)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        HIcon({ name: 'chevron', iconSize: 18, color: this.colors.onSurfaceVariant })
      }
      .layoutWeight(1)
      .alignItems(VerticalAlign.Center)
      .onClick((): void => { void this.openSource(src); })
      .hoverEffect(HoverEffect.Highlight)

      Column({ space: 2 }) {
        Text('编辑')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.primary)
          .padding({ left: 8, right: 4, top: 4, bottom: 4 })
          .accessibilityDescription(`编辑 ${src.name}`)
          .onClick((): void => { this.openEditForm(src); })
        Text(this.pendingDeleteId === src.id ? '确认删除' : '删除')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.pendingDeleteId === src.id ? this.colors.error : this.colors.onSurfaceVariant)
          .padding({ left: 8, right: 4, top: 4, bottom: 4 })
          .accessibilityDescription(`删除 ${src.name}`)
          .onClick((): void => { void this.removeSource(src); })
      }
      .alignItems(HorizontalAlign.End)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ bottom: 8 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(VerticalAlign.Center)
  }

  /** 目录态顶部：当前源 + 返回源列表 + 未保存密码时的临时密码输入 */
  @Builder
  dirHeader() {
    Column() {
      Row() {
        Text('\u2039 源列表')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.primary)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
          .onClick((): void => { this.backToSources(); })
          .hoverEffect(HoverEffect.Highlight)
        Text(this.activeSource !== null ? this.activeSource.name : '')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 10 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 6 })

      if (this.activePassword.length === 0) {
        Row({ space: 8 }) {
          TextInput({ text: this.activePassword, placeholder: '输入 WebDAV 密码' })
            .type(InputType.Password)
            .height(HMOS_TOUCH_TARGET_MIN)
            .fontSize(HMOS_FONT_BODY_S)
            .layoutWeight(1)
            .onChange((v: string): void => { this.activePassword = v; })
          Button('连接')
            .buttonStyle(ButtonStyleMode.NORMAL)
            .height(HMOS_TOUCH_TARGET_MIN)
            .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
            .onClick((): void => { this.loadDir(); })
        }
        .width('100%')
        .margin({ bottom: 6 })
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  breadcrumbBar() {
    Row() {
      if (parentDir(this.dir).length > 0 || this.dir.length > 0) {
        Text('\u2039 上一级')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.primary)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
          .onClick((): void => {
            this.dir = parentDir(this.dir);
            this.loadDir();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      Text(this.dir.length === 0 ? '/' : `/${this.dir}`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ left: 8 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .margin({ top: HMOS_GAP_CARD, bottom: 6 })
  }

  private isImported(row: RemoteEntryRow): boolean {
    return this.importedPaths.indexOf(this.localPathOf(row.name)) >= 0;
  }

  @Builder
  entryRow(row: RemoteEntryRow) {
    Row() {
      Row() {
        Text(row.isDir ? '\uD83D\uDCC1' : (row.importable ? '\uD83D\uDCD6' : '\u2022'))
          .fontSize(HMOS_FONT_BODY_L)
          .width(24)
        Column() {
          Text(row.name)
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .width('100%')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(row.isDir ? '目录' : row.sizeText)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .layoutWeight(1)
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        if (row.isDir) {
          this.dir = normalizeDir(row.path);
          this.loadDir();
        } else if (row.importable) {
          this.importFile(row);
        } else {
          ToastHelper.short('这个文件不是支持的书籍格式');
        }
      })
      if (this.importing === row.name) {
        LoadingProgress()
          .width(20)
          .height(20)
          .color(this.colors.primary)
      } else if (!row.isDir && row.importable) {
        if (this.isImported(row)) {
          Text('阅读')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onPrimary)
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .margin({ right: 6 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(this.colors.primary)
            .accessibilityDescription(`阅读 ${row.name}`)
            .onClick((): void => { this.openReader(row); })
          Text('更新')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.primary)
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
            .accessibilityDescription(`重新导入 ${row.name}`)
            .onClick((): void => { this.importFile(row); })
        } else {
          Text('导入')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.primary)
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
        }
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ bottom: 8 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(VerticalAlign.Center)
    .hoverEffect(HoverEffect.Highlight)
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Navigation() {
      Column() {
        Scroll() {
          Column() {
            if (this.activeSource === null) {
              if (this.showAddSource) {
                this.sourceForm()
              }
              Row() {
                Text('已保存的书库源')
                  .fontSize(HMOS_FONT_TITLE_S)
                  .fontColor(this.colors.onSurface)
                  .layoutWeight(1)
                Text(`共 ${this.sources.length} 个`)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
              }
              .width('100%')
              .margin({ top: HMOS_GAP_CARD, bottom: 8 })

              ForEach(this.sources, (src: WebDavSource) => {
                this.sourceRow(src)
              }, (src: WebDavSource): string => src.id)

              if (this.sources.length === 0) {
                Text('还没有保存的 WebDAV 源。点右上「+」添加，或用上方表单带入备份账号；密码可加密保存，点源即可进入目录浏览书籍。')
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .width('100%')
                  .textAlign(TextAlign.Center)
                  .padding(HMOS_GAP_SECTION)
              }
            } else {
              this.dirHeader()

              if (this.errorText.length > 0) {
                Text(this.errorText)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.error)
                  .width('100%')
                  .padding(HMOS_GAP_CARD)
                  .borderRadius(HMOS_RADIUS_CARD)
                  .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.08))
              }

              if (this.connected) {
                this.breadcrumbBar()
                if (this.rows.length === 0) {
                  Text(this.loading ? '正在读取目录…' : '这个目录里没有书籍文件')
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.onSurfaceVariant)
                    .width('100%')
                    .padding(HMOS_GAP_SECTION)
                    .textAlign(TextAlign.Center)
                } else {
                  ForEach(this.rows, (row: RemoteEntryRow) => {
                    this.entryRow(row)
                  }, (row: RemoteEntryRow) => `${row.path}-${row.size}-${row.importable}`)
                }
              }
            }

            Blank().height(HMOS_GAP_SECTION)
          }
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Auto)
        .align(Alignment.Top)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title('WebDAV 书库', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
