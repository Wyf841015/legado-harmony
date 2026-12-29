/**
 * 封面相册（设置 → 封面 → 封面相册 / 上游 CoverAlbums）。
 *
 * 迁移来源（GPL-3.0，legado 上游 HapeLee/legado-with-MD3）：
 *   ui/main/settings/CoverAlbumScreen.kt
 *   domain/model/CoverAlbum.kt（CoverAlbum / CoverAlbumImage）
 *   data/repository/CoverAlbumRepository.kt
 *
 * 功能：
 *   · 相册列表（名称 + 浅色/深色图片数）
 *   · 新建 / 重命名 / 删除相册
 *   · 进相册后按「浅色 / 深色」两档管理图片，从系统相册导入（可多选）
 *   · 删除单张图片（先删文件再删记录）
 *
 * 文件落盘：`<filesDir>/covers/<albumId>/`，数据库只存**相对路径**。
 *   选图器给的是**临时授权 URI**，不复制过来会「导入成功、重启后变空白」——
 *   这与「导入本地书籍」踩过的坑是同一个（Android SAF 的长期授权在鸿蒙侧没有等价物）。
 *
 * 删除顺序（重要）：先删物理文件，成功后再删记录。
 *   反过来的话，删记录成功、删文件失败 → 沙箱里留下永远看不到也删不掉的孤儿文件。
 */
import { TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { BottomSheet } from '../ui/BottomSheet';
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import fs from '@ohos.file.fs';
import common from '@ohos.app.ability.common';
import { ToastHelper } from '../ui/ToastHelper';
import { AppPrefs } from '../utils/AppPrefs';
import { CoverAlbumRuntime, PREF_SELECTED_COVER_ALBUM } from '../service/CoverAlbumRuntime';
import { DbProvider } from '../data/db/DbProvider';
import { CoverAlbumDao } from '../data/dao/CoverAlbumDao';
import { CoverAlbum, CoverAlbumImage } from '../core/CoverAlbum';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_FULL, HMOS_RADIUS_TAG, HMOS_RADIUS_SMALL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { ResourceColorTokens } from '../theme/ResourceColorTokens';
import { SemanticColors } from '../theme/SemanticColors';
import { HIcon } from '../ui/HarmonyIcon';

const DELETE_SHEET_HEIGHT: number = 660;
const ALBUM_EDITOR_SHEET_HEIGHT: number = 660;
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 图片所在子目录（相对 filesDir） */
const COVER_DIR: string = 'covers';
/** 相册内每行图片数 */
const GRID_COLS: number = 3;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 相册列表项：带上图片数，避免每行再查一次 */
class AlbumRow {
  album: CoverAlbum = new CoverAlbum();
  lightCount: number = 0;
  darkCount: number = 0;

  constructor(album: CoverAlbum, lightCount: number, darkCount: number) {
    this.album = album;
    this.lightCount = lightCount;
    this.darkCount = darkCount;
  }
}

/** 视图模式：列表 or 相册内 */
class ViewMode {
  static readonly LIST: number = 0;
  static readonly ALBUM: number = 1;
}

@Entry
@Component
struct CoverAlbumsPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private albums: AlbumRow[] = [];
  @State private mode: number = ViewMode.LIST;
  @State private currentAlbumId: string = '';
  @State private currentAlbumName: string = '';
  /** 相册内：0 = 浅色，1 = 深色 */
  @State private darkTab: number = 0;
  @State private images: CoverAlbumImage[] = [];
  @State private isLoading: boolean = false;
  @State private loadError: string = '';
  /** 设为默认封面相册的相册 id（'' = 不使用相册封面） */
  @State private selectedAlbumId: string = '';

  /* 相册命名弹窗 */
  @State private showAlbumEditor: boolean = false;
  @State private isNewAlbum: boolean = true;
  @State private fAlbumName: string = '';

  /* 删除确认 */
  @State private deleteKind: string = '';   // '' | 'album' | 'image'
  @State private deleteId: string = '';
  @State private deleteLabel: string = '';

  private dao: CoverAlbumDao | null = null;
  private ctx: common.Context | null = null;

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
    this.loadAlbums();
  }

  aboutToAppear(): void {
    this.ctx = getContext(this) as common.Context;
    AppPrefs.getString(this.ctx, PREF_SELECTED_COVER_ALBUM, '').then((id: string): void => {
      this.selectedAlbumId = id;
    }).catch((): void => {
    });
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.dao = new CoverAlbumDao(store);
      return this.loadAlbums();
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  /** 沙箱绝对路径（展示用） */
  private absPath(rel: string): string {
    if (this.ctx === null) {
      return rel;
    }
    return `${this.ctx.filesDir}/${rel}`;
  }

  private async loadAlbums(): Promise<void> {
    if (this.dao === null) {
      return;
    }
    this.isLoading = true;
    this.loadError = '';
    try {
      const list: CoverAlbum[] = await this.dao.albums();
      const rows: AlbumRow[] = [];
      for (let i = 0; i < list.length; i++) {
        const light: CoverAlbumImage[] = await this.dao.images(list[i].id, false);
        const dark: CoverAlbumImage[] = await this.dao.images(list[i].id, true);
        rows.push(new AlbumRow(list[i], light.length, dark.length));
      }
      this.albums = rows;
    } catch (raw) {
      this.loadError = raw instanceof Error ? raw.message : String(raw);
      this.albums = [];
    } finally {
      this.isLoading = false;
    }
  }

  private async loadImages(): Promise<void> {
    if (this.dao === null || this.currentAlbumId.length === 0) {
      return;
    }
    this.isLoading = true;
    try {
      this.images = await this.dao.images(this.currentAlbumId, this.darkTab === 1);
    } catch (raw) {
      this.images = [];
      ToastHelper.short(`加载图片失败：${raw instanceof Error ? raw.message : String(raw)}`);
    } finally {
      this.isLoading = false;
    }
  }

  private enterAlbum(a: CoverAlbum): void {
    this.currentAlbumId = a.id;
    this.currentAlbumName = a.name;
    this.darkTab = 0;
    this.mode = ViewMode.ALBUM;
    this.loadImages().catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  private backToList(): void {
    this.mode = ViewMode.LIST;
    this.currentAlbumId = '';
    this.currentAlbumName = '';
    this.images = [];
    this.loadAlbums().catch((e: Error) => {
      ToastHelper.short(`刷新失败：${e.message}`);
    });
  }

  /* ─────────── 相册增删改 ─────────── */

  private openNewAlbum(): void {
    this.isNewAlbum = true;
    this.fAlbumName = '';
    this.showAlbumEditor = true;
  }

  private openRenameAlbum(a: CoverAlbum): void {
    this.isNewAlbum = false;
    this.currentAlbumId = a.id;
    this.fAlbumName = a.name;
    this.showAlbumEditor = true;
  }

  private submitAlbum(): void {
    if (this.dao === null) {
      return;
    }
    const name: string = this.fAlbumName.trim();
    if (name.length === 0) {
      ToastHelper.short('相册名不能为空');
      return;
    }
    if (!this.isNewAlbum && this.currentAlbumId.length > 0) {
      this.dao.renameAlbum(this.currentAlbumId, name).then((): Promise<void> => this.loadAlbums())
        .then((): void => {
          this.showAlbumEditor = false;
          ToastHelper.short('已重命名');
        }).catch((e: Error) => {
          ToastHelper.short(`重命名失败：${e.message}`);
        });
      return;
    }
    const now: number = Date.now();
    const a = new CoverAlbum();
    a.id = `album_${now}`;
    a.name = name;
    a.sortNumber = this.albums.length;
    a.createdAt = now;
    a.updatedAt = now;
    this.dao.upsertAlbum(a).then((): Promise<void> => this.loadAlbums()).then((): void => {
      this.showAlbumEditor = false;
      ToastHelper.short('已新建相册');
    }).catch((e: Error) => {
      ToastHelper.short(`新建失败：${e.message}`);
    });
  }

  /** 设为 / 取消默认封面相册（无封面的书会从该相册随机取一张） */
  private toggleDefaultAlbum(a: CoverAlbum): void {
    if (this.ctx === null) {
      return;
    }
    const next: string = this.selectedAlbumId === a.id ? '' : a.id;
    this.selectedAlbumId = next;
    CoverAlbumRuntime.setSelectedAlbum(this.ctx, next).then((): void => {
      ToastHelper.short(next.length > 0 ? '已设为默认封面相册' : '已取消默认封面相册');
    }).catch((e: Error): void => {
      ToastHelper.short(`保存失败：${e.message}`);
    });
  }

  private doDelete(): void {
    if (this.dao === null || this.ctx === null) {
      return;
    }
    const kind: string = this.deleteKind;
    const id: string = this.deleteId;
    this.deleteKind = '';
    this.deleteId = '';
    this.deleteLabel = '';

    if (kind === 'album') {
      // 先删相册目录下的物理文件，再删记录
      const dir: string = `${this.ctx.filesDir}/${COVER_DIR}/${id}`;
      try {
        if (fs.accessSync(dir)) {
          fs.rmdirSync(dir);
        }
      } catch (e) {
        // 目录不存在或删不掉都不阻断记录清理
      }
      if (this.selectedAlbumId === id) {
        this.selectedAlbumId = '';
        if (this.ctx !== null) {
          AppPrefs.setString(this.ctx, PREF_SELECTED_COVER_ALBUM, '').catch((): void => {
          });
          CoverAlbumRuntime.refresh(this.ctx).catch((): void => {
          });
        }
      }
      this.dao.deleteAlbum(id).then((): Promise<void> => {
        if (this.mode === ViewMode.ALBUM && this.currentAlbumId === id) {
          this.backToList();
          return Promise.resolve();
        }
        return this.loadAlbums();
      }).then((): void => {
        ToastHelper.short('已删除相册');
      }).catch((e: Error) => {
        ToastHelper.short(`删除失败：${e.message}`);
      });
      return;
    }

    // 删单张图片：先删文件，成功或文件已不存在才删记录
    const target: CoverAlbumImage | undefined = this.findImage(id);
    if (target !== undefined) {
      try {
        const abs: string = this.absPath(target.path);
        if (fs.accessSync(abs)) {
          fs.unlinkSync(abs);
        }
      } catch (e) {
        ToastHelper.short('文件删除失败，已保留记录');
        return;
      }
    }
    this.dao.deleteImage(id).then((): Promise<void> => this.loadImages()).then((): void => {
      if (this.ctx !== null && this.selectedAlbumId === this.currentAlbumId) {
        CoverAlbumRuntime.refresh(this.ctx).catch((): void => {
        });
      }
      ToastHelper.short('已删除图片');
    }).catch((e: Error) => {
      ToastHelper.short(`删除失败：${e.message}`);
    });
  }

  private findImage(id: string): CoverAlbumImage | undefined {
    for (let i = 0; i < this.images.length; i++) {
      if (this.images[i].id === id) {
        return this.images[i];
      }
    }
    return undefined;
  }

  /* ─────────── 导入图片 ─────────── */

  private importImages(): void {
    if (this.dao === null || this.ctx === null || this.currentAlbumId.length === 0) {
      return;
    }
    const picker = new photoAccessHelper.PhotoViewPicker();
    picker.select({
      MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,
      maxSelectNumber: 9
    }).then((result: photoAccessHelper.PhotoSelectResult): Promise<void> => {
      return this.copyPicked(result.photoUris);
    }).catch((e: Error) => {
      // 用户取消选择不是错误，不弹提示
      if (e.message.indexOf('cancel') < 0 && e.message.indexOf('Cancel') < 0) {
        ToastHelper.short(`选择图片失败：${e.message}`);
      }
    });
  }

  private async copyPicked(uris: string[]): Promise<void> {
    if (this.dao === null || this.ctx === null) {
      return;
    }
    const dir: string = `${this.ctx.filesDir}/${COVER_DIR}/${this.currentAlbumId}`;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      ToastHelper.short(`创建目录失败：${e instanceof Error ? e.message : String(e)}`);
      return;
    }

    const now: number = Date.now();
    let ok: number = 0;
    let failed: number = 0;
    for (let i = 0; i < uris.length; i++) {
      const src: string = uris[i];
      // 从 uri 尾部推断扩展名，认不出来就按 .jpg
      let ext: string = '.jpg';
      const lower: string = src.toLowerCase();
      const known: string[] = ['.jpg', '.jpeg', '.png', '.webp', '.bmp', '.heic'];
      for (let k = 0; k < known.length; k++) {
        if (lower.indexOf(known[k]) >= 0) {
          ext = known[k];
          break;
        }
      }
      const fileName: string = `cover_${now}_${i}${ext}`;
      const rel: string = `${COVER_DIR}/${this.currentAlbumId}/${fileName}`;
      const dst: string = `${this.ctx.filesDir}/${rel}`;
      try {
        const srcFile = fs.openSync(src, fs.OpenMode.READ_ONLY);
        try {
          fs.copyFileSync(srcFile.fd, dst);
        } finally {
          fs.closeSync(srcFile);
        }
        const im = new CoverAlbumImage();
        im.id = `ci_${now}_${i}`;
        im.albumId = this.currentAlbumId;
        im.fileName = fileName;
        im.path = rel;
        im.dark = this.darkTab === 1;
        im.sortNumber = this.images.length + i;
        im.createdAt = now;
        await this.dao.insertImage(im);
        ok++;
      } catch (e) {
        failed++;
      }
    }
    await this.loadImages();
    if (this.ctx !== null && this.selectedAlbumId === this.currentAlbumId) {
      CoverAlbumRuntime.refresh(this.ctx).catch((): void => {
      });
    }
    if (failed > 0) {
      ToastHelper.short(`导入 ${ok} 张，${failed} 张失败`);
    } else {
      ToastHelper.short(`已导入 ${ok} 张${this.darkTab === 1 ? '（深色）' : '（浅色）'}`);
    }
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
    if (this.showAlbumEditor) {
      this.showAlbumEditor = false;
      return true;
    }
    return false;
  }

  build() {
    Stack() {
      Navigation() {
        Column() {

          Scroll() {
            Column() {
              if (this.mode === ViewMode.LIST) {
                this.listView()
              } else {
                this.albumView()
              }
              Blank().height(HMOS_GAP_SECTION)
            }
            .width('100%')
            .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
          }
          .layoutWeight(1)
          .width('100%')
          .scrollBar(BarState.Off)
          .align(Alignment.Top)
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.colors.background)
        .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
      }
      .hideTitleBar(false)
      .title(this.mode === ViewMode.LIST ? '封面相册' : this.currentAlbumName, {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.showAlbumEditor) {
        BottomSheet({
          show: true,
          title: this.isNewAlbum ? '新建相册' : '重命名相册',
          sheetHeight: ALBUM_EDITOR_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.showAlbumEditor = false;
          },
        }) {
          this.albumEditorSheetContent()
        }
      } else if (this.deleteKind.length > 0) {
        BottomSheet({
          show: true,
          title: this.deleteKind === 'album' ? '删除相册' : '删除图片',
          sheetHeight: DELETE_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.deleteKind = '';
            this.deleteId = '';
            this.deleteLabel = '';
          },
        }) {
          this.deleteSheetContent()
        }
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      if (this.mode === ViewMode.LIST) {
        Stack() {
            HIcon({ name: 'add', iconSize: 22,
              color: this.colors.onPrimary })
          }
          .animation({ duration: 150, curve: Curve.FastOutSlowIn })
          .width(CIRCLE_BTN_SIZE)
          .height(CIRCLE_BTN_SIZE)
          .borderRadius(CIRCLE_BTN_SIZE / 2)
          .backgroundColor(this.colors.primary)
          .accessibilityDescription('新建相册')
          .onClick((): void => {
            this.openNewAlbum();
          })
          .hoverEffect(HoverEffect.Highlight)
      } else {
        Text('导入图片')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onPrimary)
          .height(HMOS_TOUCH_TARGET_MIN)
          .padding({ left: 14, right: 14 })
          .borderRadius(HMOS_RADIUS_FULL)
          .backgroundColor(this.colors.primary)
          .onClick((): void => {
            this.importImages();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  /* ─────────── 相册列表 ─────────── */

  @Builder
  listView() {
    Column() {
      Text('相册是一组自定义封面图，分为浅色 / 深色两套。设为默认封面相册后，没有封面的书会从这里随机取一张封面。')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .lineHeight(17)
        .margin({ bottom: 12 })

      if (this.loadError.length > 0) {
        Text(this.loadError)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.error)
          .width('100%')
          .margin({ bottom: 8 })
      }

      if (this.albums.length === 0) {
        Column() {
          HIcon({ name: 'picture', iconSize: 48, color: this.colors.onSurfaceVariant })
            .margin({ bottom: 10 })
          Text('还没有相册\n建一个相册，把喜欢的图导进来')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurfaceVariant)
            .textAlign(TextAlign.Center)
          Text('新建相册')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.primary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .padding({ left: 18, right: 18 })
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
            .margin({ top: 14 })
            .onClick((): void => {
              this.openNewAlbum();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .padding({ top: 56, bottom: 56 })
        .alignItems(HorizontalAlign.Center)
      } else {
        ForEach(this.albums, (r: AlbumRow) => {
          Column() {
            Row() {
              Column() {
                Text(r.album.name.length > 0 ? r.album.name : '(未命名相册)')
                  .fontSize(HMOS_FONT_BODY_L)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.colors.onSurface)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                Text(`浅色 ${r.lightCount} 张 · 深色 ${r.darkCount} 张`)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .width('100%')
                  .margin({ top: 2 })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              HIcon({ name: 'chevron_right', iconSize: 16, color: this.colors.onSurfaceVariant })
            }
            .width('100%')
            Row() {
              Text(r.album.id === this.selectedAlbumId ? '取消默认' : '设为默认封面')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.primary)
                .height(28)
                .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .padding({ left: 10, right: 10 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
                .onClick((): void => {
                  this.toggleDefaultAlbum(r.album);
                })
                .hoverEffect(HoverEffect.Highlight)
              Text('重命名')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.primary)
                .height(28)
                .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .padding({ left: 10, right: 10 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
                .onClick((): void => {
                  this.openRenameAlbum(r.album);
                })
                .hoverEffect(HoverEffect.Highlight)
              Blank()
              Text('删除相册')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.error)
                .height(28)
                .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .padding({ left: 10, right: 10 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.10))
                .onClick((): void => {
                  this.deleteKind = 'album';
                  this.deleteId = r.album.id;
                  this.deleteLabel = r.album.name;
                })
                .hoverEffect(HoverEffect.Highlight)
            }
            .width('100%')
            .margin({ top: 8 })
          }
          .width('100%')
          .padding(HMOS_GAP_CARD)
          .margin({ bottom: 8 })
          .borderRadius(HMOS_RADIUS_CARD)
          .backgroundColor(this.colors.surfaceContainerLow)
          .onClick((): void => {
            this.enterAlbum(r.album);
          })
          .hoverEffect(HoverEffect.Highlight)
        }, (r: AlbumRow) => `${r.album.id}_${r.album.id === this.selectedAlbumId ? 1 : 0}_${r.album.updatedAt}`)
      }
    }
    .width('100%')
  }

  /* ─────────── 相册内 ─────────── */

  @Builder
  albumView() {
    Column() {
      // 浅色 / 深色切换
      Row() {
        ForEach([0, 1], (t: number) => {
          Column() {
            Text(t === 0 ? '浅色图' : '深色图')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.darkTab === t ? this.colors.primary : this.colors.onSurfaceVariant)
              .height(32)
            Divider()
              .strokeWidth(2)
              .color(this.darkTab === t ? this.colors.primary : Color.Transparent)
              .width(28)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Center)
          .responseRegion({ x: 0, y: -5, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .onClick((): void => {
            if (this.darkTab === t) {
              return;
            }
            this.darkTab = t;
            this.loadImages().catch((e: Error) => {
              ToastHelper.short(`切换失败：${e.message}`);
            });
          })
          .hoverEffect(HoverEffect.Highlight)
        }, (t: number) => `${t}`)
      }
      .width('100%')
      .margin({ bottom: 12 })

      if (this.images.length === 0) {
        Column() {
          HIcon({ name: 'picture', iconSize: 48, color: this.colors.onSurfaceVariant })
            .margin({ bottom: 8 })
          Text(this.darkTab === 1 ? '还没有深色图' : '还没有浅色图')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurfaceVariant)
          Text('点右上角「导入图片」从系统相册选择')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ top: 4 })
        }
        .width('100%')
        .padding({ top: 56, bottom: 56 })
        .alignItems(HorizontalAlign.Center)
      } else {
        // 三列网格
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.images, (im: CoverAlbumImage) => {
            Stack({ alignContent: Alignment.TopEnd }) {
              Image(`file://${this.absPath(im.path)}`)
                .width('100%')
                .height('100%')
                .objectFit(ImageFit.Cover)
                .borderRadius(HMOS_RADIUS_SMALL)
              Stack() {
                  HIcon({ name: 'close', iconSize: 20,
                    color: SemanticColors.onScrim() })
                }
                .animation({ duration: 150, curve: Curve.FastOutSlowIn })
                .width(22)
                .height(22)
                .responseRegion({ x: 0, y: -11, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .borderRadius(HMOS_RADIUS_SMALL)
                .backgroundColor(ResourceColorTokens.scrim(this.colors))
                .margin({ top: 4, right: 4 })
                .accessibilityDescription('删除图片')
                .onClick((): void => {
                  this.deleteKind = 'image';
                  this.deleteId = im.id;
                  this.deleteLabel = im.fileName;
                })
                .hoverEffect(HoverEffect.Highlight)
            }
            .width(`${100 / GRID_COLS - 2}%`)
            .aspectRatio(0.75)
            .margin({ right: '1.5%', left: '1.5%', bottom: 8 })
          }, (im: CoverAlbumImage) => im.id)
        }
        .width('100%')
      }

      Text('图片只存在本机应用目录，不上传。数据库只记相对路径，应用升级后仍能找到。')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .lineHeight(17)
        .margin({ top: 12 })
    }
    .width('100%')
  }

  /* ─────────── 相册命名弹窗 ─────────── */
  /* ── albumEditorSheetContent（系统半模态承载：遮罩/动画/关闭/材质/安全区由框架负责）── */
  @Builder
  albumEditorSheetContent() {
    TextInput({ text: this.fAlbumName, placeholder: '如：水墨山水' })
      .height(HMOS_TOUCH_TARGET_MIN)
      .fontSize(HMOS_FONT_BODY_M)
      .fontColor(this.colors.onSurface)
      .placeholderColor(this.colors.onSurfaceVariant)
      .backgroundColor(this.colors.surfaceContainer)
      .borderRadius(HMOS_RADIUS_BUTTON)
      .width('100%')
      .margin({ bottom: 14 })
      .onChange((v: string): void => {
        this.fAlbumName = v;
      })
    Row() {
      Text('取消')
        .fontSize(HMOS_FONT_BODY_L)
        .fontColor(this.colors.primary)
        .height(HMOS_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
        .onClick((): void => {
          this.showAlbumEditor = false;
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('保存')
        .fontSize(HMOS_FONT_BODY_L)
        .fontColor(this.colors.onPrimary)
        .height(HMOS_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(this.colors.primary)
        .margin({ left: 12 })
        .onClick((): void => {
          this.submitAlbum();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
  }
  /* ── deleteSheetContent（系统半模态承载：遮罩/动画/关闭/材质/安全区由框架负责）── */
  @Builder
  deleteSheetContent() {
    Text(this.deleteKind === 'album'
      ? `确定删除相册「${this.deleteLabel}」？相册里的所有图片会被一并删除，无法恢复。`
      : '确定删除这张图片？文件会从本机删除，无法恢复。')
      .fontSize(HMOS_FONT_BODY_M)
      .fontColor(this.colors.onSurfaceVariant)
      .margin({ bottom: 16 })
    Row() {
      Text('取消')
        .fontSize(HMOS_FONT_BODY_L)
        .fontColor(this.colors.primary)
        .height(HMOS_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
        .onClick((): void => {
          this.deleteKind = '';
          this.deleteId = '';
          this.deleteLabel = '';
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('删除')
        .fontSize(HMOS_FONT_BODY_L)
        .fontColor(this.colors.onError)
        .height(HMOS_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(this.colors.error)
        .margin({ left: 12 })
        .onClick((): void => {
          this.doDelete();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
  }
}
