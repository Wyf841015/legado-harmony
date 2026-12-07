/**
 * 远程书库（WebDAV）导入页。
 *
 * 上游：ui/book/import/remote/RemoteBookScreen.kt（WebDAV 上的书库列表 → 下载 → 入书架）
 *
 * 本页做三件事：
 *   1. 填/复用 WebDAV 连接信息（地址、账号、密码、书库目录）→ 连接 → 列目录；
 *   2. 目录可进入 / 返回上一级，只把书籍扩展名标成可导入；
 *   3. 点文件 → 二进制下载到沙箱 books/ → 解析目录 → 入书架。
 *
 * 密码**不落盘**（只存本页内存）；地址/账号/目录在连接成功后写入 preferences，
 * 下次进页面自动带上，省得每次重填（凭据类信息一律不落盘）。
 */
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
  RemoteEntryRow, sortEntries, joinDir, parentDir, breadcrumbsOf, baseNameOf
} from '../viewmodel/RemoteBookViewModel';
import { AppPrefs } from '../utils/AppPrefs';
import { ServerDao, serverLabelOf } from '../data/dao/ServerDao';
import { Server, ServerWebDavConfig } from '../core/Server';
import { FileUtils } from '../utils/FileUtils';
import { LocalBookLoader, LocalBookTocResult, LocalBookKind } from '../book/LocalBookLoader';
import { coverWithDouban } from '../core/bookmeta/DoubanBookMeta';
import { Book, BOOK_LOCAL_TAG, BOOK_TYPE_TEXT, BOOK_TYPE_IMAGE } from '../core/Book';
import { BookChapter } from '../core/BookChapter';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_L,
  HMOS_FONT_CAPTION_M, HMOS_FONT_SUBTITLE_L, HMOS_FONT_TITLE_S, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_MARGIN_SIDE, HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD, HMOS_RADIUS_FULL, HMOS_RADIUS_TAG,
  HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;
const LOCAL_BOOK_DIR_NAME: string = 'books';
/** 沿用备份页保存的连接信息（不含密码） */
const PREF_WD_BASE_URL: string = 'webdavBaseUrl';
const PREF_WD_USERNAME: string = 'webdavUsername';
const PREF_WD_REMOTE_DIR: string = 'webdavRemoteDir';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct RemoteBookPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private baseUrl: string = '';
  @State private username: string = '';
  @State private password: string = '';
  @State private dir: string = '';
  @State private rows: RemoteEntryRow[] = [];
  @State private loading: boolean = false;
  @State private errorText: string = '';
  @State private connected: boolean = false;
  @State private importing: string = '';
  /** 已保存的服务器（多套连接配置，密码不落盘） */
  @State private servers: Server[] = [];
  @State private serverName: string = '';

  private repo: BookRepository | null = null;

  /** 首次显示紧跟 aboutToAppear，跳过一次，避免开页查两遍库 */
  private firstShowHandled: boolean = false;

  /**
   * 从子页返回时刷新。本页是 @Entry 页面，这个钩子由框架调用;
   * 缺了它就是「在子页改完数据，返回看到的还是旧列表」。
   * 这里调用的方法与 aboutToAppear 里是同一个，行为一致。
   */
  onPageShow(): void {
    if (!this.firstShowHandled) {
      this.firstShowHandled = true;
      return;
    }
    this.loadServers();
  }

  aboutToAppear(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    if (!FileUtils.isInited()) {
      FileUtils.initWithContext(ctx as common.Context);
    }
    // 连接信息沿用备份页保存的值（密码不落盘，需要每次输入）
    AppPrefs.getString(ctx, PREF_WD_BASE_URL, '').then((v: string) => {
      this.baseUrl = v;
      return AppPrefs.getString(ctx, PREF_WD_USERNAME, '');
    }).then((v: string) => {
      this.username = v;
      return AppPrefs.getString(ctx, PREF_WD_REMOTE_DIR, '');
    }).then((v: string) => {
      this.dir = v;
    }).catch((): void => {});
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.repo = new BookRepository(store);
      return this.loadServers();
    }).catch((e: Error) => {
      this.errorText = `数据库未就绪：${e.message}`;
    });
  }

  private async loadServers(): Promise<void> {
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const dao: ServerDao = new ServerDao(store);
      this.servers = await dao.all();
    } catch (e) {
      this.servers = [];
    }
  }

  /** 用某条已存服务器的地址/账号填表（密码仍需手输） */
  private applyServer(server: Server): void {
    const cfg: ServerWebDavConfig | null = server.getWebDavConfig();
    if (cfg === null) {
      ToastHelper.short('这条服务器没有可用配置');
      return;
    }
    this.baseUrl = cfg.url;
    this.username = cfg.username;
    this.password = '';
    this.serverName = serverLabelOf(server);
    ToastHelper.short('已带入地址与账号，请补密码');
  }

  /** 把当前填写内容存成一条服务器（密码刻意不写库） */
  private async saveServer(): Promise<void> {
    const url: string = this.baseUrl.trim();
    if (url.length === 0) {
      ToastHelper.short('先填地址再保存');
      return;
    }
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const dao: ServerDao = new ServerDao(store);
      const cfg: ServerWebDavConfig = {
        url: url,
        username: this.username.trim(),
        // 传进去也只是为了让实体结构完整：DAO 写库前会统一剥掉密码
        password: this.password
      };
      const name: string = this.serverName.trim().length > 0
        ? this.serverName.trim() : url;
      const sort: number = await dao.nextSortNumber();
      await dao.saveWebDav(name, cfg, sort);
      await this.loadServers();
      ToastHelper.short('已保存（密码不入库，下次需重输）');
    } catch (raw) {
      const err = raw as Error;
      ToastHelper.short(`保存失败：${err.message}`);
    }
  }

  private async removeServer(server: Server): Promise<void> {
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const dao: ServerDao = new ServerDao(store);
      await dao.delete(server.id);
      await this.loadServers();
      ToastHelper.short('已删除');
    } catch (raw) {
      const err = raw as Error;
      ToastHelper.short(`删除失败：${err.message}`);
    }
  }

  private client(): WebDavClient {
    const cfg: WebDavConfig = new WebDavConfig();
    cfg.baseUrl = this.baseUrl.trim();
    cfg.username = this.username.trim();
    cfg.password = this.password;
    cfg.remoteDir = '';
    return new WebDavClient(cfg);
  }

  /** 列当前目录 */
  private async loadDir(): Promise<void> {
    if (this.loading) {
      return;
    }
    if (this.baseUrl.trim().length === 0) {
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
      // 连接成功才保存非凭据字段（密码不落盘）
      const ctx = getContext(this) as common.UIAbilityContext;
      AppPrefs.setString(ctx, PREF_WD_BASE_URL, this.baseUrl.trim()).catch((): void => {});
      AppPrefs.setString(ctx, PREF_WD_USERNAME, this.username.trim()).catch((): void => {});
      AppPrefs.setString(ctx, PREF_WD_REMOTE_DIR, this.dir).catch((): void => {});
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
      const target: string = `${dirPath}/${row.name}`;
      if (fs.accessSync(target)) {
        fs.unlinkSync(target);
      }
      const file = fs.openSync(target, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
      try {
        fs.writeSync(file.fd, resp.bytes);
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
      book.type = toc.kind === LocalBookKind.PDF ? BOOK_TYPE_IMAGE : BOOK_TYPE_TEXT;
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
      ToastHelper.short(`已导入《${book.name}》，共 ${chapters.length} 章`);
    } catch (raw) {
      ToastHelper.short(`导入失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    } finally {
      this.importing = '';
    }
  }

  /**
   * 标题栏右侧内容（原自绘顶栏的右侧操作）。
   *
   * 自绘顶栏拿不到系统返回手势与标题动效，且 `.systemMaterial()` 挂在普通 Row 上
   * 不生效（`Material inactive: out of scope`）；改由 Navigation 标题栏承载。
   */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      if (this.connected) {
        Text(this.loading ? '…' : '\u21BB')
          .fontSize(HMOS_FONT_SUBTITLE_L)
          .fontColor(this.colors.onSurfaceVariant)
          .width(CIRCLE_BTN_SIZE)
          .height(CIRCLE_BTN_SIZE)
          .textAlign(TextAlign.Center)
          .borderRadius(CIRCLE_BTN_SIZE / 2)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .accessibilityDescription('刷新')
          .onClick((): void => {
            this.loadDir();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  @Builder
  formCard() {
    Column() {
      Row() {
        Text('WebDAV 连接')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.tertiary)
          .layoutWeight(1)
        Text('密码从不保存')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 6 })

      // 已存服务器：点一下带地址与账号（密码仍需手输）
      if (this.servers.length > 0) {
        Scroll() {
          Row() {
            ForEach(this.servers, (server: Server, i: number) => {
              Row() {
                Text(serverLabelOf(server))
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.primary)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .constraintSize({ maxWidth: 150 })
                HIcon({ name: 'xmark', iconSize: HMOS_FONT_CAPTION_L, color: this.colors.onSurfaceVariant })
                  .padding({ left: 6, right: 2 })
                  .accessibilityDescription('关闭')
                  .onClick((): void => {
                    this.removeServer(server);
                  })
                  .hoverEffect(HoverEffect.Highlight)
              }
              .padding({ left: 10, right: 8, top: 4, bottom: 4 })
              .margin({ right: 6 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
              .onClick((): void => {
                this.applyServer(server);
              })
              .hoverEffect(HoverEffect.Highlight)
            }, (server: Server, i: number) => `srv-${server.id}-${i}`)
          }
        }
        .width('100%')
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .margin({ bottom: 8 })
      }
      TextInput({ text: this.baseUrl, placeholder: 'https://dav.example.com/dav' })
        .height(40)
        .fontSize(HMOS_FONT_BODY_S)
        .onChange((v: string): void => {
          this.baseUrl = v;
        })
      TextInput({ text: this.username, placeholder: '账号' })
        .height(40)
        .fontSize(HMOS_FONT_BODY_S)
        .margin({ top: 8 })
        .onChange((v: string): void => {
          this.username = v;
        })
      TextInput({ text: this.password, placeholder: '密码（不保存）' })
        .type(InputType.Password)
        .height(40)
        .fontSize(HMOS_FONT_BODY_S)
        .margin({ top: 8 })
        .onChange((v: string): void => {
          this.password = v;
        })
      TextInput({ text: this.dir, placeholder: '书库目录（留空=根目录）' })
        .height(40)
        .fontSize(HMOS_FONT_BODY_S)
        .margin({ top: 8 })
        .onChange((v: string): void => {
          this.dir = v.replace('/^\\/+|\\/+$/g', '');
        })
      Button(this.loading ? '连接中…' : '连接并列出书目')
        .buttonStyle(ButtonStyleMode.EMPHASIZED)
        .width('100%')
        .height(40)
        .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .margin({ top: 10 })
        .enabled(!this.loading)
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .onClick((): void => {
          this.loadDir();
        })

      Row() {
        TextInput({ text: this.serverName, placeholder: '给这台服务器起个名字' })
          .height(40)
          .fontSize(HMOS_FONT_BODY_S)
          .layoutWeight(1)
          .onChange((v: string): void => {
            this.serverName = v;
          })
        Button('保存')
          .buttonStyle(ButtonStyleMode.NORMAL)
          .height(40)
          .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .margin({ left: 8 })
          .enabled(this.baseUrl.trim().length > 0)
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick((): void => {
            this.saveServer();
          })
      }
      .width('100%')
      .margin({ top: 8 })
      .alignItems(VerticalAlign.Center)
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

  @Builder
  entryRow(row: RemoteEntryRow) {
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
      if (this.importing === row.name) {
        LoadingProgress()
          .width(20)
          .height(20)
          .color(this.colors.primary)
      } else if (!row.isDir && row.importable) {
        Text('导入')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.primary)
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ bottom: 8 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      if (row.isDir) {
        this.dir = row.path;
        this.loadDir();
      } else if (row.importable) {
        this.importFile(row);
      } else {
        ToastHelper.short('这个文件不是支持的书籍格式');
      }
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Navigation() {
      Column() {

        Scroll() {
          Column() {
            this.formCard()

            if (this.errorText.length > 0) {
              Text(this.errorText)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.error)
                .width('100%')
                .padding(HMOS_GAP_CARD)
                .margin({ top: HMOS_GAP_CARD })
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
    .title('远程书库', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
