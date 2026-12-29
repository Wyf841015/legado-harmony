/**
 * 书籍详情编辑页（书籍详情 → 编辑 / 上游 MainRouteBookInfoEdit）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/book/info/BookInfoEditActivity.kt / BookInfoEditViewModel.kt
 *
 * 覆盖字段（对应 legado Book 实体的「自定义」系列）：
 *   name（书名）/ author（作者）/ customTag（自定义标签）/ customCoverUrl（自定义封面）
 *   / customIntro（自定义简介）/ canUpdate（允许更新）
 *
 * 设计要点：
 *   · 上游把「自定义」与「原始」分开存（customXxx 覆盖 xxx，原始值仍保留供换源/刷新还原）
 *     —— 本页遵循同样语义，只写 customXxx 字段，不改 intro/coverUrl 这类原始值
 *   · 书名与作者是主数据，改动会直接反映到书架与阅读页
 *   · 保存走 BookDao.update([book])，整实体落库（该方法是全字段 UPDATE）
 *
 * 已覆盖：书名/作者/自定义标签/自定义封面（含从相册选图 + 清除）/自定义简介/能否更新。
 * 未覆盖（如实标注）：分组迁移（属书架管理）、书源切换（属 BookSourceDebug）、
 *   字数/目录计数编辑（书源刷新时自动回填，手改会被覆盖）。
 */
import { TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { HIcon } from '../ui/HarmonyIcon';
import { router } from '@kit.ArkUI';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { BookDao } from '../data/dao/BookDao';
import { Book, BOOK_TYPE_TEXT, BOOK_TYPE_IMAGE } from '../core/Book';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M,
  HMOS_FONT_TITLE_S, HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_MARGIN_SIDE, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_CARD, HMOS_RADIUS_TAG, HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN, HMOS_BUTTON_HEIGHT_NORMAL} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

class BookInfoEditParams {
  bookUrl: string = '';
}

@Entry
@Component
struct BookInfoEditPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private bookUrl: string = '';
  @State private loaded: boolean = false;

  @State private fName: string = '';
  @State private fAuthor: string = '';
  @State private fCustomTag: string = '';
  @State private fCustomCover: string = '';
  @State private fCustomIntro: string = '';
  @State private fCanUpdate: boolean = true;
  /** 数据类型：false=文字，true=漫画。书源类型标错时用户在这里手工修正 */
  @State private fIsComic: boolean = false;

  /** 原始值（只读展示，让用户知道"不填就沿用这个"） */
  @State private origIntro: string = '';
  @State private origCover: string = '';
  @State private origOrigin: string = '';

  private dao: BookDao | null = null;
  private book: Book | null = null;

  aboutToAppear(): void {
    const params = router.getParams() as BookInfoEditParams;
    this.bookUrl = params !== undefined && params !== null && params.bookUrl !== undefined
      ? params.bookUrl : '';
    if (this.bookUrl.length === 0) {
      ToastHelper.short('缺少 bookUrl 参数');
      return;
    }
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.dao = new BookDao(store);
      return this.dao.flowGetBook(this.bookUrl);
    }).then((b: Book | null) => {
      if (b === null) {
        ToastHelper.short('书籍不存在');
        return;
      }
      this.book = b;
      this.fName = b.name;
      this.fAuthor = b.author;
      this.fCustomTag = b.customTag;
      this.fCustomCover = b.customCoverUrl;
      this.fCustomIntro = b.customIntro;
      this.fCanUpdate = b.canUpdate;
      this.fIsComic = b.isImage();
      this.origIntro = b.intro;
      this.origCover = b.coverUrl;
      this.origOrigin = b.originName.length > 0 ? b.originName : b.origin;
      this.loaded = true;
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  /**
   * 从相册选一张封面。
   *
   * 上游封面走「设置 → 封面 → 相册」，本页直接把选图放在自定义封面字段旁边 ——
   * 改封面时用户就在这一页，跳出去再选反而绕。
   * 选中后写进 customCoverUrl（file:// 形式的相册 URI），由 Book 的自定义封面字段持久化。
   */
  private async pickCoverFromAlbum(): Promise<void> {
    try {
      const options: photoAccessHelper.PhotoSelectOptions = new photoAccessHelper.PhotoSelectOptions();
      options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
      options.maxSelectNumber = 1;
      const picker: photoAccessHelper.PhotoViewPicker = new photoAccessHelper.PhotoViewPicker();
      const result: photoAccessHelper.PhotoSelectResult = await picker.select(options);
      if (result.photoUris.length === 0) {
        return;
      }
      this.fCustomCover = result.photoUris[0];
      ToastHelper.short('已选择封面，记得保存');
    } catch (raw) {
      const err = raw as BusinessError;
      const message: string = (err !== null && err !== undefined && err.message !== undefined)
        ? err.message : `${raw}`;
      console.warn('[BookInfoEdit] 选封面失败: ' + message);
      ToastHelper.short('未选择图片');
    }
  }

  /** 清除自定义封面（回到书源封面） */
  private clearCustomCover(): void {
    this.fCustomCover = '';
    ToastHelper.short('已清除自定义封面，保存后生效');
  }

  private save(): void {
    if (this.dao === null || this.book === null) {
      return;
    }
    if (this.fName.trim().length === 0) {
      ToastHelper.short('书名不能为空');
      return;
    }
    const b: Book = this.book;
    b.name = this.fName.trim();
    b.author = this.fAuthor.trim();
    b.customTag = this.fCustomTag.trim();
    b.customCoverUrl = this.fCustomCover.trim();
    b.customIntro = this.fCustomIntro;
    b.canUpdate = this.fCanUpdate;
    // 手工修正类型：先清掉所有「可由书源推导」的位（保留 local / notShelf 等），
    // 再按用户选择重设。直接给 type 赋值会误伤这些附加位。
    b.removeAllBookType();
    b.addType(this.fIsComic ? BOOK_TYPE_IMAGE : BOOK_TYPE_TEXT);
    this.dao.update([b]).then((): void => {
      ToastHelper.short('已保存');
      router.back();
    }).catch((e: Error) => {
      ToastHelper.short(`保存失败：${e.message}`);
    });
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Navigation() {
      Column() {

        Scroll() {
          Column() {
            this.basicCard()
            this.customCard()
            this.noteCard()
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
    .title('编辑书籍信息', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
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
      Text('保存')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onPrimary)
        .height(CIRCLE_BTN_SIZE)
        .padding({ left: 16, right: 16 })
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.primary)
        .textAlign(TextAlign.Center)
        .onClick((): void => {
          this.save();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  @Builder
  basicCard() {
    Column() {
      Text('基本信息')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .width('100%')
        .margin({ bottom: 10 })
      this.field('书名', this.fName, '', (v: string): void => {
        this.fName = v;
      })
      this.field('作者', this.fAuthor, '可留空', (v: string): void => {
        this.fAuthor = v;
      })
      Row() {
        Text('允许更新')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.fCanUpdate })
          .selectedColor(switchSelectedColor(this.colors))
          .switchPointColor(switchPointColor(this.colors))
          .switchStyle(switchStyleFor(this.colors))
          .onChange((v: boolean): void => {
            this.fCanUpdate = v;
          })
      }
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)

      // 数据类型：书源类型位标错时（漫画被写成文字）在这里手工纠正
      Row() {
        Text('数据类型')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        Button('文字')
          .buttonStyle(ButtonStyleMode.NORMAL)
          .fontSize(HMOS_FONT_CAPTION_L)
          .height(HMOS_BUTTON_HEIGHT_NORMAL)
          .backgroundColor(this.fIsComic ? this.colors.surfaceContainerHigh : this.colors.primary)
          .fontColor(this.fIsComic ? this.colors.onSurface : this.colors.onPrimary)
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick((): void => {
            this.fIsComic = false;
          })
        Button('漫画')
          .buttonStyle(ButtonStyleMode.NORMAL)
          .fontSize(HMOS_FONT_CAPTION_L)
          .height(HMOS_BUTTON_HEIGHT_NORMAL)
          .backgroundColor(this.fIsComic ? this.colors.primary : this.colors.surfaceContainerHigh)
          .fontColor(this.fIsComic ? this.colors.onPrimary : this.colors.onSurface)
          .margin({ left: 8 })
          .onClick((): void => {
            this.fIsComic = true;
          })
      }
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)
      .margin({ top: 4 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  customCard() {
    Column() {
      Text('自定义（覆盖书源提供的内容）')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .width('100%')
        .margin({ bottom: 10 })

      this.field('自定义标签', this.fCustomTag, '如：玄幻,连载中（留空则用书源分类）', (v: string): void => {
        this.fCustomTag = v;
      })
      this.field('自定义封面 URL', this.fCustomCover, this.origCover.length > 0
        ? `留空则用书源封面：${this.origCover}` : '留空则用书源封面', (v: string): void => {
        this.fCustomCover = v;
      })

      // 相册选图（等价上游「设置 → 封面 → 从相册选择」），选完立即预览
      Row() {
        Button('从相册选封面')
          .buttonStyle(ButtonStyleMode.NORMAL)
          .height(HMOS_BUTTON_HEIGHT_NORMAL)
          .responseRegion({ x: 0, y: -3, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .layoutWeight(1)
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick((): void => {
            this.pickCoverFromAlbum();
          })
        Button('清除')
          .buttonStyle(ButtonStyleMode.TEXTUAL)
          .height(HMOS_BUTTON_HEIGHT_NORMAL)
          .responseRegion({ x: 0, y: -3, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .margin({ left: 8 })
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick((): void => {
            this.clearCustomCover();
          })
        if (this.fCustomCover.length > 0) {
          Image(this.fCustomCover)
            .width(40)
            .height(56)
            .borderRadius(HMOS_RADIUS_TAG)
            .objectFit(ImageFit.Cover)
            .margin({ left: 8 })
            .alt($r('app.media.app_icon'))
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 8, bottom: 10 })

      Text('自定义简介')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 4 })
      TextArea({ text: this.fCustomIntro, placeholder: this.origIntro.length > 0
        ? '留空则用书源简介' : '留空则用书源简介' })
        .height(120)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceContainer)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .width('100%')
        .onChange((v: string): void => {
          this.fCustomIntro = v;
        })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  noteCard() {
    Column() {
      Text('说明')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.tertiary)
        .width('100%')
        .margin({ bottom: 6 })
      Text(`· 「自定义」字段只覆盖显示，书源原始内容仍保留，清空即还原\n`
        + `· 当前书源：${this.origOrigin.length > 0 ? this.origOrigin : '（本地书籍）'}\n`
        + '· 换源 / 封面图片选择 / 分组迁移不在本页，属各自独立入口')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .lineHeight(18)
      if (this.origIntro.length > 0) {
        Text(`原简介：${this.origIntro}`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 8 })
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  field(label: string, value: string, placeholder: string, onChange: (v: string) => void) {
    Column() {
      Text(label)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 4 })
      TextInput({ text: value, placeholder: placeholder })
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceContainer)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .width('100%')
        .onChange(onChange)
    }
    .width('100%')
    .margin({ bottom: 10 })
  }
}
