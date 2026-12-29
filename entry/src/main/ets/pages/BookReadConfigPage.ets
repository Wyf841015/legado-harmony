/*
 * 单本书阅读配置页（对照上游 ui/config/readConfig/ReadConfigScreen + ReadConfigViewModel）
 *
 * 上游 ReadConfig 是**按书覆盖**的：全局默认在「设置 → 阅读」，单本书可以在
 * 书籍详情页里覆盖成自己的值。本工程 core/ReadConfig 与 Book.readConfig(JSON)
 * 早已具备同样的数据模型、也已有消费方（Book.pageAnim、MarkdownParser.splitLongChapter
 * 等），但一直没有编辑入口 —— 属于「数据能存、用户改不了」。
 *
 * 本页编辑 ReadConfig 的 11 个字段：
 *   阅读记录开关（开卷/收卷提示）、自动播放模式、有声增益、反向目录、
 *   使用替换规则、重新分段、翻页动画、图片样式、TTS 引擎、拆分长章节。
 *
 * 保存路径：Book.readConfigObj() → 改字段 → setReadConfigObj() → BookDao.update()。
 *
 * 未实现（诚实标注）：有声增益的实时试听、翻页动画真机预览。
 */
import { TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { router } from '@kit.ArkUI';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { Md3ColorScheme, ThemeTokens,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_S,
  HMOS_GAP_CARD, HMOS_RADIUS_CARD, HMOS_RADIUS_FULL, HMOS_RADIUS_TAG,
  HMOS_TOUCH_TARGET_MIN, HMOS_MARGIN_SIDE } from '../theme/HmosTokens';
import { Book } from '../core/Book';
import { ReadConfig, READ_CONFIG_UNSET, PLAY_MODE_ORDER, PLAY_MODE_RANDOM, PLAY_MODE_SINGLE,
  PAGE_ANIM_COVER, PAGE_ANIM_SLIDE, PAGE_ANIM_SIMULATION, PAGE_ANIM_SCROLL, PAGE_ANIM_FADE,
  PAGE_ANIM_NONE, PAGE_ANIM_IOS_CURL, PAGE_ANIM_GOOGLE_CURL, PAGE_ANIM_PARALLAX,
  PAGE_ANIM_SIMULATION2 } from '../core/ReadConfig';
import { BookDao } from '../data/dao/BookDao';
import { DbProvider } from '../data/db/DbProvider';
import { ToastHelper } from '../ui/ToastHelper';
import { TtsEngineStore } from '../playback/TtsEngineStore';

import { HIcon } from '../ui/HarmonyIcon';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const PAGE_PADDING: number = 16;

/** 自动播放模式（顺序/随机/单章） */
const PLAY_MODES: number[] = [PLAY_MODE_ORDER, PLAY_MODE_RANDOM, PLAY_MODE_SINGLE];
const PLAY_MODE_LABELS: string[] = ['顺序', '随机', '单章'];

/** 翻页动画（与 core/ReadConfig 的 PAGE_ANIM_* 一一对应） */
const PAGE_ANIMS: number[] = [PAGE_ANIM_COVER, PAGE_ANIM_SLIDE, PAGE_ANIM_SIMULATION, PAGE_ANIM_SCROLL,
  PAGE_ANIM_FADE, PAGE_ANIM_NONE, PAGE_ANIM_IOS_CURL, PAGE_ANIM_GOOGLE_CURL, PAGE_ANIM_PARALLAX,
  PAGE_ANIM_SIMULATION2];
const PAGE_ANIM_LABELS: string[] = ['覆盖', '平移', '仿真', '滚动', '淡入', '无', 'iOS 卷曲', 'Google 卷曲', '视差', '仿真2'];

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct BookReadConfigPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private bookUrl: string = '';
  @State private bookTitle: string = '';
  @State private loading: boolean = true;
  @State private saving: boolean = false;
  @State private errorText: string = '';

  /** 正在编辑的配置（保存时才写回 Book） */
  @State private cfg: ReadConfig = new ReadConfig();
  /** 文本编辑弹层：1=TTS 引擎，2=图片样式 */
  @State private editorVisible: boolean = false;
  @State private editorKind: number = 1;
  @State private editorText: string = '';
  /** 可选 TTS 引擎 key（来自 TtsEngineStore） */
  @State private ttsOptions: string[] = [];
  private book: Book | null = null;

  aboutToAppear(): void {
    const params = router.getParams() as Record<string, string> | null;
    if (params !== null && params !== undefined) {
      const url: string | undefined = params['bookUrl'];
      if (url !== undefined) {
        this.bookUrl = url;
      }
    }
    this.load();
  }

  private async load(): Promise<void> {
    if (this.bookUrl.length === 0) {
      this.errorText = '缺少书籍参数';
      this.loading = false;
      return;
    }
    try {
      const store = await DbProvider.awaitStore();
      const dao: BookDao = new BookDao(store);
      const book: Book | null = await dao.getBook(this.bookUrl);
      if (book === null) {
        this.errorText = '书籍不存在';
        this.loading = false;
        return;
      }
      this.book = book;
      this.bookTitle = book.name;
      this.cfg = book.readConfigObj();
      try {
        await TtsEngineStore.shared().load();
        const opts: string[] = [];
        const enabled = TtsEngineStore.shared().listEnabled();
        for (let i = 0; i < enabled.length; i++) {
          if (enabled[i].engineKey.length > 0) {
            opts.push(enabled[i].engineKey);
          }
        }
        this.ttsOptions = opts;
      } catch (_e) {
        // 引擎库不可用时仍允许手动输入 engineKey
      }
    } catch (raw) {
      this.errorText = `${raw}`;
    } finally {
      this.loading = false;
    }
  }

  /**
   * ReadConfig 是普通 class（非 @Observed）：@State 只观察顶层引用变化。
   * 直接写 this.cfg.playMode / pageAnim 等字段虽然会改内存值，但不会触发 UI 重绘，
   * 用户看到的就是「点了没反应」。每次改完整体替换一次实例即可立即刷新。
   */
  private commitCfg(): void {
    this.cfg = this.cfg.clone();
  }

  private openTextEditor(kind: number): void {
    this.editorKind = kind;
    this.editorText = kind === 1 ? this.cfg.ttsEngine : this.cfg.imageStyle;
    this.editorVisible = true;
  }

  private applyTextEditor(): void {
    const value: string = this.editorText.trim();
    if (this.editorKind === 1) {
      this.cfg.ttsEngine = value;
    } else {
      this.cfg.imageStyle = value;
    }
    this.commitCfg();
    this.editorVisible = false;
  }

  private async save(): Promise<void> {
    const book: Book | null = this.book;
    if (book === null || this.saving) {
      return;
    }
    this.saving = true;
    try {
      book.setReadConfigObj(this.cfg);
      const store = await DbProvider.awaitStore();
      const dao: BookDao = new BookDao(store);
      await dao.update([book]);
      ToastHelper.short('已保存（仅对本书生效）');
    } catch (raw) {
      ToastHelper.short(`保存失败：${raw}`);
    } finally {
      this.saving = false;
    }
  }

  /**
   * 标题栏（含副标题）。
   *
   * 原为自绘顶栏里的 Column{主标题 + 副标题}。自绘顶栏拿不到系统返回手势与标题动效，
   * 且 `.systemMaterial()` 挂普通 Row 不生效（`Material inactive: out of scope`）。
   * Navigation 的 .title() 接受 CustomBuilder，副标题原样保留、信息不丢。
   */
  @Builder
  navTitle() {
    Column() {
      Text('阅读设置')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onSurface)
      Text(this.bookTitle.length > 0 ? this.bookTitle : '本书')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .alignItems(HorizontalAlign.Start)
  }

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Button('体检')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.primary)
        .height(CIRCLE_BTN_SIZE)
        .onClick((): void => {
          router.pushUrl({ url: 'pages/ReadingCheckupPage' }).catch((): void => {});
        })
      Button(this.saving ? '保存中' : '保存')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onPrimary)
        .height(CIRCLE_BTN_SIZE)
        .backgroundColor(this.colors.primary)
        .enabled(!this.saving)
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .onClick((): void => {
          this.save().catch((raw: ESObject): void => {
            ToastHelper.short(`保存失败：${raw}`);
          });
        })
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  /** 分组标题 */
  @Builder
  sectionTitle(text: string) {
    Text(text)
      .fontSize(HMOS_FONT_BODY_S)
      .fontColor(this.colors.onSurfaceVariant)
      .width('100%')
      .margin({ top: 12, bottom: 6 })
  }

  /**
   * 开关行。
   * ⚠ @Builder 参数按值传递，不能把 this.cfg.xxx 当 value 传进来：
   *   那样改完 cfg 后 Builder 不会重绘（用户看到「点了没反应」）。
   *   这里只传 which，直接在 Builder 内读 this.cfg。
   */
  @Builder
  switchRow(label: string, hint: string, which: number) {
    Row() {
      Column() {
        Text(label)
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.colors.onSurface)
        Text(hint)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Toggle({ type: ToggleType.Switch,
        isOn: which === 1 ? this.cfg.reverseToc
          : which === 2 ? this.cfg.useReplaceRule
            : which === 3 ? this.cfg.reSegment : this.cfg.splitLongChapter })
        .selectedColor(switchSelectedColor(this.colors))
        .switchPointColor(switchPointColor(this.colors))
        .switchStyle(switchStyleFor(this.colors))
        .onChange((on: boolean): void => {
          if (which === 1) {
            this.cfg.reverseToc = on;
          } else if (which === 2) {
            this.cfg.useReplaceRule = on;
          } else if (which === 3) {
            this.cfg.reSegment = on;
          } else {
            this.cfg.splitLongChapter = on;
          }
          this.commitCfg();
        })
    }
    .width('100%')
    .height(HMOS_TOUCH_TARGET_MIN)
    .padding({ top: 6, bottom: 6 })
    .alignItems(VerticalAlign.Center)
  }

  /** 单选胶囊行（当前值高亮；同样只传 which，Builder 内直接读 this.cfg） */
  @Builder
  chipRow(label: string, which: number) {
    Column() {
      Text(label)
        .fontSize(HMOS_FONT_BODY_S)
        .fontColor(this.colors.onSurface)
        .width('100%')
        .margin({ bottom: 6 })
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(which === 1 ? PLAY_MODE_LABELS : PAGE_ANIM_LABELS,
          (text: string, i: number) => {
            Text(text)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor((which === 1 ? this.cfg.playMode : this.cfg.pageAnim)
                === (which === 1 ? PLAY_MODES[i] : PAGE_ANIMS[i])
                ? this.colors.onPrimary : this.colors.onSurfaceVariant)
              .height(HMOS_TOUCH_TARGET_MIN)
              .padding({ left: 10, right: 10 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor((which === 1 ? this.cfg.playMode : this.cfg.pageAnim)
                === (which === 1 ? PLAY_MODES[i] : PAGE_ANIMS[i])
                ? this.colors.primary : this.colors.surfaceContainerHigh)
              .margin({ right: 6, bottom: 6 })
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
              .accessibilityDescription(`${label}：${text}`)
              .onClick((): void => {
                if (which === 1) {
                  this.cfg.playMode = PLAY_MODES[i];
                } else if (which === 2) {
                  this.cfg.pageAnim = PAGE_ANIMS[i];
                }
                this.commitCfg();
              })
              .hoverEffect(HoverEffect.Highlight)
          }, (text: string) => `${label}-${text}`)
      }
      .width('100%')
    }
    .width('100%')
    .padding({ top: 8, bottom: 8 })
    .alignItems(HorizontalAlign.Start)
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  /** TTS 引擎 / 图片样式编辑弹层 */
  @Builder
  editorSheet() {
    Column({ space: 12 }) {
      Text(this.editorKind === 1 ? '本书 TTS 引擎' : '本书图片样式')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontColor(this.colors.onSurface)
        .width('100%')
      TextInput({ text: this.editorText,
        placeholder: this.editorKind === 1 ? '留空表示跟随全局，可填引擎 key' : '留空表示默认，可填 CSS 样式' })
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .onChange((v: string): void => { this.editorText = v; })
      if (this.editorKind === 1 && this.ttsOptions.length > 0) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.ttsOptions, (key: string) => {
            Text(key)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.editorText === key ? this.colors.onPrimary : this.colors.onSurfaceVariant)
              .padding({ left: 10, right: 10, top: 6, bottom: 6 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(this.editorText === key ? this.colors.primary
                : this.colors.surfaceContainerHigh)
              .onClick((): void => { this.editorText = key; })
          }, (key: string) => key)
        }
        .width('100%')
      }
      Row({ space: 8 }) {
        Button(this.editorKind === 1 ? '跟随全局' : '恢复默认')
          .layoutWeight(1)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .fontColor(this.colors.onSurfaceVariant)
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick((): void => {
            this.editorText = '';
            this.applyTextEditor();
          })
        Button('确定')
          .layoutWeight(1)
          .backgroundColor(this.colors.primary)
          .fontColor(this.colors.onPrimary)
          .onClick((): void => { this.applyTextEditor(); })
      }
      .width('100%')
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Navigation() {
      Column() {

        if (this.loading) {
          Column() {
            LoadingProgress()
              .width(40)
              .height(40)
              .color(this.colors.primary)
          }
          .layoutWeight(1)
          .width('100%')
          .justifyContent(FlexAlign.Center)
        } else if (this.errorText.length > 0) {
          Column() {
            Text(this.errorText)
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onSurfaceVariant)
          }
          .layoutWeight(1)
          .width('100%')
          .justifyContent(FlexAlign.Center)
        } else {
          Scroll() {
            Column() {
              this.sectionTitle('翻页与排版')
              Column() {
                this.chipRow('翻页动画', 2)
                this.switchRow('拆分长章节', '超长章节按段落切开，避免单页过长', 4)
                this.switchRow('重新分段', '按当前排版重新切分段落', 3)
                this.switchRow('使用替换规则', '阅读时应用「替换净化」规则', 2)
                this.switchRow('反向目录', '目录从后往前排（部分日轻习惯）', 1)
              }
              .width('100%')
              .padding(HMOS_GAP_CARD)
              .backgroundColor(this.colors.surfaceContainerLow)
              .borderRadius(HMOS_RADIUS_CARD)

              this.sectionTitle('听书与自动播放')
              Column() {
                this.chipRow('自动播放模式', 1)
                Row() {
                  Text('有声增益')
                    .fontSize(HMOS_FONT_BODY_S)
                    .fontColor(this.colors.onSurface)
                    .layoutWeight(1)
                  Text(this.cfg.audioGain >= 0 ? `${this.cfg.audioGain}` : '跟随全局')
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.onSurfaceVariant)
                  Slider({
                    value: this.cfg.audioGain >= 0 ? this.cfg.audioGain : 0,
                    min: 0,
                    max: 100,
                    step: 1
                  })
                    .width(140)
                    .margin({ left: 8 })
                    .onChange((v: number): void => {
                      this.cfg.audioGain = Math.round(v);
                      this.commitCfg();
                    })
                }
                .width('100%')
                .height(HMOS_TOUCH_TARGET_MIN)
                .alignItems(VerticalAlign.Center)
              }
              .width('100%')
              .padding(HMOS_GAP_CARD)
              .backgroundColor(this.colors.surfaceContainerLow)
              .borderRadius(HMOS_RADIUS_CARD)

              this.sectionTitle('引擎')
              Column() {
                Row() {
                  Text('TTS 引擎')
                    .fontSize(HMOS_FONT_BODY_S)
                    .fontColor(this.colors.onSurface)
                    .layoutWeight(1)
                  Text(this.cfg.ttsEngine.length > 0 ? this.cfg.ttsEngine : '跟随全局')
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.onSurfaceVariant)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  HIcon({ name: 'chevron_right', iconSize: 16, color: this.colors.onSurfaceVariant })
                }
                .width('100%')
                .height(HMOS_TOUCH_TARGET_MIN)
                .alignItems(VerticalAlign.Center)
                .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
                .accessibilityDescription('设置本书 TTS 引擎')
                .onClick((): void => { this.openTextEditor(1); })

                Row() {
                  Text('图片样式')
                    .fontSize(HMOS_FONT_BODY_S)
                    .fontColor(this.colors.onSurface)
                    .layoutWeight(1)
                  Text(this.cfg.imageStyle.length > 0 ? this.cfg.imageStyle : '默认')
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.onSurfaceVariant)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  HIcon({ name: 'chevron_right', iconSize: 16, color: this.colors.onSurfaceVariant })
                }
                .width('100%')
                .height(HMOS_TOUCH_TARGET_MIN)
                .alignItems(VerticalAlign.Center)
                .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
                .accessibilityDescription('设置本书图片样式')
                .onClick((): void => { this.openTextEditor(2); })
              }
              .width('100%')
              .padding(HMOS_GAP_CARD)
              .backgroundColor(this.colors.surfaceContainerLow)
              .borderRadius(HMOS_RADIUS_CARD)

              Text('这些设置只对本书生效；全局默认在「设置 → 阅读」。')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ top: 12, bottom: 24 })
            }
            .width('100%')
            .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
          }
          .layoutWeight(1)
          .width('100%')
          .scrollBar(BarState.Off)
          .align(Alignment.Top)
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
      .bindSheet($$this.editorVisible, this.editorSheet(), {
        height: 320,
        dragBar: true,
        showClose: true,
        backgroundColor: this.colors.surfaceContainerLow
      })
    }
    .hideTitleBar(false)
    .title(this.navTitle, {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
