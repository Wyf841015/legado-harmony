/**
 * 自定义主题（对照上游 ui/config/SettingsCustomThemeScreen + SettingsThemeManageScreen）。
 *
 * 一块页里做两件事：上半调色（色相/饱和/明度 + 预设种子色 + 实时预览 + 应用/保存），
 * 下半管理已保存的主题（应用 / 删除）。上游拆成两个路由，这里合成一页 ——
 * 调完色紧接着就要保存，来回跳页反而费事。
 *
 * 配色派生在 theme/CustomThemeRegistry.ets，落盘与换肤在 viewmodel/CustomThemeViewModel.ets。
 */
import { AppListItem as MdListItem } from '../ui/ListItem';
import { BottomSheet } from '../ui/BottomSheet';
import { HIconButton, TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { AppColorPicker, ColorSelectEvent } from '../ui/ColorPicker';
import { SegmentedControl, SegmentChangeEvent } from '../ui/SegmentedControl';
import {
  APP_DARK_MODE_KEY, DARK_MODE_LABELS, DarkModeSetting, SettingsViewModel
} from '../viewmodel/SettingsViewModel';
import { PrefsSettingsStore } from '../utils/PrefsSettingsStore';
import { HIcon } from '../ui/HarmonyIcon';
import { router } from '@kit.ArkUI';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ToastHelper } from '../ui/ToastHelper';
import {
  CustomThemeEntry, buildCustomScheme, colorOfHsl, hslOf, schemeNameOfSeed
} from '../theme/CustomThemeRegistry';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { AppPrefs } from '../utils/AppPrefs';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { MaterialPrefs } from '../theme/MaterialPrefs';
import { MaterialGlobalConfig } from '../theme/ImmersiveMaterialConfig';
import { ARGB_MASK_ALPHA, MD3_RADIUS_FULL, Md3ColorScheme, ThemeTokens,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { PresetPalettes } from '../theme/PresetPalettes';
import { SystemChrome } from '../theme/SystemChrome';
import {
  loadCustomThemes, saveCustomTheme, deleteCustomTheme, applyCustomTheme, mergeCustomThemes
} from '../viewmodel/CustomThemeViewModel';
import { exportThemePack, parseThemePack, ThemePackParseResult } from '../theme/ThemePackIO';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { blurStyleFor, glassOn } from '../theme/MaterialBlur';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_RADIUS_TAG, HMOS_RADIUS_FULL, HMOS_FONT_TITLE_S,
  HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S,
  HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON
} from '../theme/HmosTokens';
import { AppButton, APP_BTN_DANGER_TONAL, APP_BTN_LG, APP_BTN_MD, APP_BTN_NEUTRAL, APP_BTN_PRIMARY, APP_BTN_SM, APP_BTN_TEXT, APP_BTN_TONAL } from '../ui/AppButton';
/** 材质强度偏移的可选值（-1 更薄 / 0 原样 / +1 更厚） */
const INTENSITY_VALUES: number[] = [-1, 0, 1];
const INTENSITY_LABELS: string[] = ['更薄', '标准', '更厚'];

/** 材质预览：色带高度 / 中间玻璃层高度（两层高度差 = 上下露出的「内容」，用来体现模糊） */
const MATERIAL_PREVIEW_BAND_H: number = 76;
const MATERIAL_PREVIEW_GLASS_H: number = 44;

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 几个好看的起手种子色：色板定义在 theme/PresetPalettes，页面不再写死颜色字面量 */
const SEED_PRESETS: number[] = PresetPalettes.themeSeedPresets();

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct CustomThemePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  /** 预设配色（从设置页移入，与「设置」平级的主题页统一承载） */
  @State private themeVm: SettingsViewModel = new SettingsViewModel(new PrefsSettingsStore());
  @State private schemeSwatch: number = 0;
  /** 深色模式（从设置页「外观」移入，分段控件的镜像值） */
  @State private darkModeIndex: number = DarkModeSetting.FOLLOW_SYSTEM;
  /** SettingsViewModel 是普通类，字段变化不触发重绘；用它强制刷新副标题 */
  @State private darkTick: number = 0;

  /** 种子色的 HSL 三分量 */
  @State private hue: number = 230;
  @State private sat: number = 55;
  @State private light: number = 50;
  /** 主题名 */
  @State private themeName: string = '';
  /** 已保存主题 */
  @State private entries: CustomThemeEntry[] = [];
  /** 当前是否暗色（预览与换肤都按它算） */
  @State private dark: boolean = false;
  /** 右上角「预览明暗」底部面板是否展开 */
  @State private previewModeExpanded: boolean = false;

  /* ── 界面材质（对照上游 themeConfig 的 blur_effects / container_opacity 等） ── */
  @State private matEnabled: boolean = true;
  @State private matIntensity: number = 0;
  @State private matDarkGlass: boolean = true;
  @State private matLowPower: boolean = false;
  /**
   * 材质配置的版本号。
   *
   * diagnose()/档位/预览玻璃读的都是 MaterialPrefs（普通单例，不是 @State），
   * 不读一个 @State 的话 ArkUI 不会把它们算进依赖：改强度只有芯片自己变色，
   * 诊断文案和预览的模糊纹丝不动（真机就是这样，看着像「设置没反应」）。
   * 每次落盘/恢复都 +1，强制这几处跟着重算。
   */
  @State private matTick: number = 0;

  /* ── 阅读背景图（对照上游 themeConfig 的 background_image） ── */
  @State private bgImageUri: string = '';
  @State private bgAlpha: number = 30;

  /* ── 底部导航（对照上游 show_bottom_nav / bottom_bar_opacity） ── */
  @State private showBottomNav: boolean = true;
  @State private bottomNavOpacity: number = 100;

  /* ── 缓存：这些值原本每次 build 都重算一遍，换配色时全页重渲染 → 明显卡顿 ── */
  /** 调色器预览色板（refreshPreview 维护；原来 previewCard 一次 build 调 preview() 11 次） */
  @State private previewScheme: Md3ColorScheme = resolveColors();
  /** 预览卡片顶部那 5 个色块（单独缓存，避免 build 里新建数组） */
  @State private previewChips: number[] = [];
  /** 调色器种子色的 hex 文本 */
  @State private previewHex: string = '';
  /** 预设色板（模块级常量派生，只在进页时算一次） */
  @State private swatchPalette: number[] = [];
  /** 当前配色展示名 */
  @State private schemeLabel: string = '';

  private loaded: boolean = false;

  aboutToAppear(): void {
    // 先同步系统深浅色，再读存档 —— 跟随系统档要靠这个值解析；
    // 不 load() 的话页面显示的是「默认档 + 默认配色」，与真实生效的主题对不上
    // （深色模式从设置页搬来时漏了这一步：重进页面控件显示「跟随系统」，页面却是深色）
    this.themeVm.setSystemDark(this.readSystemDark());
    this.themeVm.load();
    this.themeVm.applyTheme();
    // 本页 dark 是调色器预览 / 材质预览玻璃色的输入，必须在 refreshPreview 之前对齐
    // 真实深浅：只在切档时赋值的话，进页面时（尤其重进深色主题下）预览会一直按浅色算。
    this.dark = this.themeVm.isDark();
    this.schemeSwatch = this.themeVm.currentSchemeSwatchColor();
    this.darkModeIndex = this.themeVm.darkModeIndex();
    this.loadMaterialPrefs();
    this.loadReaderBgPrefs();
    this.loadNavPrefs();
    const ctx = getContext(this) as common.UIAbilityContext;
    // 当前生效的配色名若是自定义主题，把它的种子色填进调色器（继续微调）
    const currentName: string | undefined = AppStorage.get<string>('appColorSchemeName');
    if (currentName !== undefined && currentName.startsWith('CUSTOM#')) {
      const hex: string = currentName.substring(7);
      const seed: number = parseInt(hex, 16);
      if (Number.isFinite(seed)) {
        const hsl: number[] = hslOf(seed);
        this.hue = Math.round(hsl[0]);
        this.sat = Math.round(hsl[1] * 100);
        this.light = Math.round(hsl[2] * 100);
      }
    }
    this.loaded = true;
    // 缓存「进页时只需要算一次」的值：色板是模块级常量派生的，展示名只随配色变，
    // 调色器预览只随 hue/sat/light/dark 变（见 refreshPreview）。
    this.swatchPalette = this.themeVm.schemeSwatchPalette();
    this.schemeLabel = this.themeVm.colorSchemeDisplayName();
    this.refreshPreview();
    loadCustomThemes(ctx).then((list: CustomThemeEntry[]) => {
      this.entries = list;
    }).catch((): void => {});
  }

  /** 系统当前是否深色（取不到一律当浅色，不抛异常） */
  private readSystemDark(): boolean {
    try {
      const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const mode: ConfigurationConstant.ColorMode | undefined = context.config.colorMode;
      if (mode === undefined) {
        return this.readCachedDark();
      }
      return mode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    } catch (raw) {
      return this.readCachedDark();
    }
  }

  /** AppStorage 里上次发布的深浅色（系统配置读不到时的兜底） */
  private readCachedDark(): boolean {
    const cached: boolean | undefined = AppStorage.get<boolean>(APP_DARK_MODE_KEY);
    return cached !== undefined ? cached : false;
  }

  /** 当前调色器对应的种子色 */
  private seed(): number {
    return colorOfHsl(this.hue, this.sat / 100, this.light / 100);
  }

  /**
   * 重算调色器预览（**只在输入真的变了时调**）。
   *
   * 之前 previewCard 里直接写 `this.preview()`，一次 build 调 11 次，
   * 每次都跑一遍 buildCustomScheme（40+ 次 HSL 换算）——
   * 换配色/拖滑块时全页重渲染，光这一个卡片就要生成 11 套色板，正是「卡一下」的来源。
   */
  /**
   * 滑块未选中轨道色：primary 的 24% 透明（MD3 inactive track 口径）。
   * 原来 5 个 Slider 都没设颜色，走的是系统默认蓝 ——
   * 切到 Elink（水墨黑白）、Phoebe（暖金）这类非蓝主题时，
   * 页面上唯一还在发蓝的就是这些滑块，很突兀。
   */
  private sliderTrack(): number {
    return Md3ColorScheme.withAlpha(this.colors.primary, 0.24);
  }

  /** 切换本页调色预览的深浅色板（不影响「深色模式」持久设置） */
  private setPreviewDark(dark: boolean): void {
    this.dark = dark;
    // 预览色板按新的深浅色重算（否则切换「暗色预览」后色块还是亮的）
    this.refreshPreview();
    ToastHelper.short(dark ? '已切换暗色预览' : '已切换亮色预览');
  }

  private refreshPreview(): void {
    const scheme: Md3ColorScheme = buildCustomScheme(this.seed(), this.dark);
    this.previewScheme = scheme;
    this.previewChips = [
      scheme.primary,
      scheme.primaryContainer,
      scheme.secondary,
      scheme.tertiary,
      scheme.error,
    ];
    this.previewHex = schemeNameOfSeed(this.seed()).substring(7);
  }

  /** 当前调色器种子色的 hex（预览用） */
  private seedHex(): string {
    return this.previewHex;
  }

  private applyNow(): void {
    const name: string = applyCustomTheme(this.seed(), this.dark);
    // AppStorage 换了对象，@StorageLink 会自动刷新页面配色
    ToastHelper.short(`已应用 ${name.substring(7)}`);
  }

  private async saveCurrent(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    try {
      const next: CustomThemeEntry[] = await saveCustomTheme(ctx, this.themeName, this.seed(), this.entries);
      this.entries = next;
      this.themeName = '';
      ToastHelper.short('已保存到自定义主题');
    } catch (raw) {
      ToastHelper.short(`保存失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    }
  }

  private async removeEntry(entry: CustomThemeEntry): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    try {
      const next: CustomThemeEntry[] = await deleteCustomTheme(ctx, entry.id, this.entries);
      this.entries = next;
      ToastHelper.short(`已删除「${entry.name}」`);
    } catch (raw) {
      ToastHelper.short(`删除失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    }
  }

  /** 导出已保存的自定义主题为主题包 JSON */
  private exportThemePackFile(): void {
    if (this.entries.length === 0) {
      ToastHelper.short('还没有保存的自定义主题可导出');
      return;
    }
    const content: string = exportThemePack(this.entries, Date.now());
    const opts: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
    opts.newFileNames = [`legado_themes_${Date.now()}.json`];
    const pickerView: picker.DocumentViewPicker = new picker.DocumentViewPicker(getContext(this));
    pickerView.save(opts).then((uris: string[]): void => {
      if (uris.length === 0) {
        return;
      }
      try {
        const file: fs.File = fs.openSync(uris[0],
          fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
        try {
          fs.writeSync(file.fd, content);
        } finally {
          fs.closeSync(file);
        }
        ToastHelper.short(`已导出 ${this.entries.length} 套主题`);
      } catch (raw) {
        ToastHelper.short(`写入主题包失败：${raw}`);
      }
    }).catch((raw: ESObject): void => {
      ToastHelper.short(`导出失败：${raw}`);
    });
  }

  /** 选择主题包 JSON 或上游主题导出 JSON，合并到自定义主题列表 */
  private async importThemePackFile(): Promise<void> {
    const opts: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    opts.maxSelectNumber = 1;
    opts.fileSuffixFilters = ['主题包 JSON|.json'];
    const pickerView: picker.DocumentViewPicker = new picker.DocumentViewPicker(getContext(this));
    let uris: string[] = [];
    try {
      uris = await pickerView.select(opts);
    } catch (raw) {
      ToastHelper.short(`选择文件失败：${raw}`);
      return;
    }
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
      ToastHelper.short(`读取主题包失败：${raw}`);
      return;
    }
    const parsed: ThemePackParseResult = parseThemePack(text);
    if (!parsed.ok) {
      ToastHelper.short(parsed.error.length > 0 ? parsed.error : '主题包解析失败');
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    try {
      const next: CustomThemeEntry[] = await mergeCustomThemes(ctx, this.entries, parsed.entries);
      this.entries = next;
      const skippedText: string = parsed.skipped > 0 ? `，跳过 ${parsed.skipped} 条` : '';
      ToastHelper.long(`已导入 ${parsed.entries.length} 套主题${skippedText}`);
    } catch (raw) {
      ToastHelper.short(`保存主题包失败：${raw}`);
    }
  }

  /**
   * 标题栏右侧内容（原自绘顶栏的右侧操作）。
   *
   * 自绘顶栏拿不到系统返回手势与标题动效，且 `.systemMaterial()` 挂在普通 Row 上
   * 不生效（`Material inactive: out of scope`）；改由 Navigation 标题栏承载。
   *
   * 原先是空心圆 / 半圆图标直接切换预览明暗，看不出用途；改为标准「更多」图标，
   * 点击从底部弹出「预览明暗」面板，与书架更多菜单等全应用弹出风格一致。
   */
  @Builder
  navMenus() {
    Row({ space: 4 }) {
      HIconButton({
        name: 'more',
        iconColor: this.colors.onSurface,
        description: '预览明暗',
        onTap: (): void => {
          this.previewModeExpanded = true;
        }
      })
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  /** 右上角「预览明暗」的底部弹出内容 */
  @Builder
  previewModeSheetContent() {
    Column() {
      MdListItem({
        title: '亮色预览',
        value: this.dark ? '' : '当前',
        showDivider: true,
        colors: this.colors,
        onItemClick: (): void => {
          this.previewModeExpanded = false;
          this.setPreviewDark(false);
        }
      })
      MdListItem({
        title: '暗色预览',
        value: this.dark ? '当前' : '',
        showDivider: false,
        colors: this.colors,
        onItemClick: (): void => {
          this.previewModeExpanded = false;
          this.setPreviewDark(true);
        }
      })
      Text('仅切换本页预览，实际深浅由「深色模式」决定')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: 12, bottom: 12 })
    }
    .width('100%')
  }

  /**
   * 实时预览：整张卡片按 previewScheme 渲染，亮/暗切换时背景、文字、色块、按钮一起翻，
   * 而不是只有几个小色块变化、其余还停在页面全局配色上（那样看不出预览效果）。
   */
  @Builder
  previewCard() {
    Column() {
      Row() {
        Text('预览')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.previewScheme.tertiary)
        Blank()
        Text(`${this.dark ? '暗色预览' : '亮色预览'} · 点击切换`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.previewScheme.primary)
          .onClick((): void => {
            this.setPreviewDark(!this.dark);
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .margin({ bottom: 10 })

      /** 模拟一屏应用界面：顶栏 + 内容区，明暗切换整块跟着翻 */
      Column() {
        Row() {
          Text('预览效果')
            .fontSize(HMOS_FONT_BODY_M)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.previewScheme.onSurface)
          Blank()
          Text(this.dark ? '暗色' : '亮色')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.previewScheme.onSurfaceVariant)
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 10, bottom: 10 })
        .backgroundColor(this.previewScheme.surfaceContainer)

        Column() {
          Row() {
            Text(this.seedHex())
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.previewScheme.onSurfaceVariant)
            Blank()
            Text(`H${Math.round(this.hue)} S${Math.round(this.sat)} L${Math.round(this.light)}`)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.previewScheme.onSurfaceVariant)
          }
          .width('100%')

          Row() {
            ForEach(this.previewChips, (c: number, idx: number) => {
              Column()
                .width(44)
                .height(44)
                .borderRadius(HMOS_RADIUS_BUTTON)
                .backgroundColor(c)
                .margin({ right: 8 })
            }, (c: number, idx: number) => `sw-${idx}-${c}`)
          }
          .width('100%')
          .margin({ top: 10 })

          Row() {
            Text('按钮示例')
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(this.previewScheme.onPrimary)
              .padding({ left: 14, right: 14, top: 8, bottom: 8 })
              .borderRadius(HMOS_RADIUS_BUTTON)
              .backgroundColor(this.previewScheme.primary)
            Text('次要')
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(this.previewScheme.onSecondaryContainer)
              .padding({ left: 14, right: 14, top: 8, bottom: 8 })
              .borderRadius(HMOS_RADIUS_BUTTON)
              .backgroundColor(this.previewScheme.secondaryContainer)
              .margin({ left: 8 })
          }
          .width('100%')
          .margin({ top: 10 })
        }
        .width('100%')
        .padding(14)
      }
      .width('100%')
      .borderRadius(HMOS_RADIUS_BUTTON)
      .backgroundColor(this.previewScheme.background)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.previewScheme.surfaceContainerLow)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  slidersCard() {
    Column() {
      Text('调色')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.tertiary)
        .width('100%')
        .margin({ bottom: 6 })

      Text(`色相 ${Math.round(this.hue)}`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
      Slider({ value: this.hue, min: 0, max: 360, step: 1 })
        .width('100%')
        .selectedColor(this.colors.primary)
        .trackColor(this.sliderTrack())
        .blockColor(this.colors.primary)
        .onChange((v: number): void => {
          this.hue = v;
          this.refreshPreview();
        })

      Text(`饱和度 ${Math.round(this.sat)}%`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 8 })
      Slider({ value: this.sat, min: 10, max: 100, step: 1 })
        .width('100%')
        .selectedColor(this.colors.primary)
        .trackColor(this.sliderTrack())
        .blockColor(this.colors.primary)
        .onChange((v: number): void => {
          this.sat = v;
          this.refreshPreview();
        })

      Text(`明度 ${Math.round(this.light)}%`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 8 })
      Slider({ value: this.light, min: 20, max: 80, step: 1 })
        .width('100%')
        .selectedColor(this.colors.primary)
        .trackColor(this.sliderTrack())
        .blockColor(this.colors.primary)
        .onChange((v: number): void => {
          this.light = v;
          this.refreshPreview();
        })

      Text('起手色')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 10, bottom: 6 })
      Row() {
        ForEach(SEED_PRESETS, (c: number) => {
          Column()
            .width(30)
            .height(30)
            .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .borderRadius(HMOS_RADIUS_CARD)
            .backgroundColor(c)
            .margin({ right: 8 })
            .onClick((): void => {
              const hsl: number[] = hslOf(c);
              this.hue = hsl[0];
              this.sat = hsl[1] * 100;
              this.light = hsl[2] * 100;
              this.refreshPreview();
            })
            .hoverEffect(HoverEffect.Highlight)
        }, (c: number, idx: number) => `seed-${idx}`)
      }
      .width('100%')
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  actionsCard() {
    Column() {
      TextInput({ text: this.themeName, placeholder: '给主题起个名（可留空）' })
        .height(40)
        .fontSize(HMOS_FONT_BODY_S)
        .onChange((v: string): void => {
          this.themeName = v;
        })
      Row() {
        AppButton({
          label: '应用',
          colors: this.colors,
          variant: APP_BTN_PRIMARY,
          sizeTier: APP_BTN_MD,
          fill: true,
          onTap: (): void => {
            this.applyNow();
          }
        })
        AppButton({
          label: '应用并保存',
          colors: this.colors,
          variant: APP_BTN_PRIMARY,
          sizeTier: APP_BTN_MD,
          fill: true,
          marginLeft: 10,
          onTap: (): void => {
            this.applyNow();
            this.saveCurrent();
          }
        })
      }
      .width('100%')
      .margin({ top: 10 })
      Text('说明：配色由种子色派生（primary/容器/表面/描边等），亮暗两套分开算；'
        + '保存后可在下面的列表里随时切回来。')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 10 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  listCard() {
    Column() {
      Row() {
        Text(`已保存 ${this.entries.length} 套`)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.tertiary)
          .layoutWeight(1)
        AppButton({
          label: '导入主题包',
          colors: this.colors,
          variant: APP_BTN_TEXT,
          sizeTier: APP_BTN_SM,
          description: '导入主题包',
          onTap: (): void => {
            this.importThemePackFile();
          }
        })
        AppButton({
          label: '导出主题包',
          colors: this.colors,
          variant: APP_BTN_TEXT,
          sizeTier: APP_BTN_SM,
          description: '导出主题包',
          onTap: (): void => {
            this.exportThemePackFile();
          }
        })
      }
      .width('100%')
      .margin({ bottom: 8 })
      if (this.entries.length === 0) {
        Text('还没有保存的自定义主题')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
      } else {
        ForEach(this.entries, (entry: CustomThemeEntry) => {
          Row() {
            Column()
              .width(28)
              .height(28)
              .borderRadius(HMOS_RADIUS_CARD)
              .backgroundColor(entry.seed | ARGB_MASK_ALPHA)
            Column() {
              Text(entry.name)
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.colors.onSurface)
                .width('100%')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(schemeNameOfSeed(entry.seed).substring(7))
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ top: 2 })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            .margin({ left: 10 })
            AppButton({
              label: '应用',
              colors: this.colors,
              variant: APP_BTN_TONAL,
              sizeTier: APP_BTN_SM,
              onTap: (): void => {
                const hsl: number[] = hslOf(entry.seed);
                this.hue = hsl[0];
                this.sat = hsl[1] * 100;
                this.light = hsl[2] * 100;
                applyCustomTheme(entry.seed, this.dark);
                ToastHelper.short(`已应用「${entry.name}」`);
              }
            })
            AppButton({
              label: '删除',
              colors: this.colors,
              variant: APP_BTN_DANGER_TONAL,
              sizeTier: APP_BTN_SM,
              marginLeft: 6,
              onTap: (): void => {
                this.removeEntry(entry);
              }
            })
          }
          .width('100%')
          .padding({ top: 8, bottom: 8 })
          .alignItems(VerticalAlign.Center)
        }, (entry: CustomThemeEntry) => entry.id)
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(HorizontalAlign.Start)
  }

  /** 从 Preferences 恢复材质配置 */
  private loadMaterialPrefs(): void {
    const ctx = getContext(this);
    MaterialPrefs.load(ctx).then((cfg: MaterialGlobalConfig): void => {
      this.matEnabled = cfg.enabled;
      this.matIntensity = cfg.intensityShift;
      this.matDarkGlass = cfg.darkGlassEnabled;
      this.matLowPower = cfg.allowOnLowPower;
      this.matTick = this.matTick + 1;
    }).catch((raw: ESObject): void => {
      console.error('[CustomThemePage] 材质配置读取失败: ' + `${raw}`);
    });
  }

  /** 落盘当前材质配置 */
  private persistMaterialPrefs(): void {
    const cfg: MaterialGlobalConfig = new MaterialGlobalConfig(this.matEnabled, this.matIntensity,
      this.matDarkGlass, this.matLowPower);
    // 先同步写进内存/AppStorage（save 的首行就是 apply），再 +1 触发本页重算，
    // 顺序不能反：反了会先按旧配置渲染一帧。
    MaterialPrefs.save(getContext(this), cfg).catch((raw: ESObject): void => {
      ToastHelper.short(`保存失败：${raw}`);
    });
    this.matTick = this.matTick + 1;
  }

  /** 材质状态文案（读 matTick 建立依赖，见字段注释） */
  private matDiag(): string {
    const tick: number = this.matTick;
    return tick >= 0
      ? ImmersiveMaterialConfig.diagnose(GlassScene.BOOKSHELF_TOP_BAR, MaterialPrefs.current())
      : '';
  }

  /** 预览里那层玻璃此刻的档位名（关掉时显示「已关闭」） */
  private matToneText(): string {
    const tick: number = this.matTick;
    if (tick < 0) {
      return '';
    }
    const cfg: MaterialGlobalConfig = MaterialPrefs.current();
    if (!glassOn(GlassScene.BOOKSHELF_BOTTOM_NAV, cfg)) {
      return '已关闭';
    }
    return `${ImmersiveMaterialConfig.toneLabel(
      ImmersiveMaterialConfig.resolveTone(GlassScene.BOOKSHELF_BOTTOM_NAV, cfg))}档`;
  }

  /** 预览玻璃的模糊档（同样要读 matTick） */
  private matBlur(): BlurStyle {
    const tick: number = this.matTick;
    return blurStyleFor(GlassScene.BOOKSHELF_BOTTOM_NAV, MaterialPrefs.current());
  }

  /** 预览玻璃的底色：材质关掉时不透明；开着时用场景 tint（深色烟熏开关靠它才看得出来） */
  private matGlassTint(): number {
    const tick: number = this.matTick;
    const cfg: MaterialGlobalConfig = MaterialPrefs.current();
    if (!glassOn(GlassScene.BOOKSHELF_BOTTOM_NAV, cfg)) {
      return this.colors.surfaceContainer;
    }
    // 场景自带的着色：浅色是 32% 白、深色是 40% 深底（darkGlassEnabled 关掉时退回浅色那个）。
    // 直接用它，预览才会跟着「深色烟熏玻璃」一起变 —— 否则那个开关在真机上也是零反馈。
    const tint: number = ImmersiveMaterialConfig.tintFor(GlassScene.BOOKSHELF_BOTTOM_NAV, this.dark, cfg);
    const tintAlpha: number = Md3ColorScheme.alphaOf(tint);
    if (tintAlpha > 0) {
      // 预览比实际薄：只取场景着色的 70% 不透明度。
      // 太低（试过 40%）时「深色烟熏玻璃」开关前后几乎看不出差别 ——
      // 深底 40% 与浅底 32% 都被压成了近乎透明；太高又会把模糊糊成一片白。
      return Md3ColorScheme.withAlpha(tint, (tintAlpha / 255) * 0.7);
    }
    // 没配着色时用一层很薄的表面色：这里是给人「看模糊」的，
    // 底色一实，五档糊出来几乎一样，反而看不出差别。
    return Md3ColorScheme.withAlpha(this.colors.surfaceContainer, 0.22);
  }

  /** 读取阅读背景图配置 */
  private loadReaderBgPrefs(): void {
    const ctx = getContext(this);
    AppPrefs.getString(ctx, 'readerBgImage', '').then((uri: string): void => {
      this.bgImageUri = uri;
    }).catch((raw: ESObject): void => {
      console.error('[CustomThemePage] 背景图读取失败: ' + `${raw}`);
    });
    AppPrefs.getNumber(ctx, 'readerBgAlpha', 30).then((v: number): void => {
      this.bgAlpha = v;
    }).catch((raw: ESObject): void => {
      console.error('[CustomThemePage] 背景透明度读取失败: ' + `${raw}`);
    });
  }

  /** 选一张图并复制到沙箱（外部 URI 重启后可能失效，必须落盘） */
  private async pickBackgroundImage(): Promise<void> {
    try {
      const picker = new photoAccessHelper.PhotoViewPicker();
      const result: photoAccessHelper.PhotoSelectResult = await picker.select({
        MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,
        maxSelectNumber: 1
      });
      if (result.photoUris.length === 0) {
        return;
      }
      const src: string = result.photoUris[0];
      const ctx = getContext(this);
      const dir: string = `${ctx.filesDir}/reader_bg`;
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir);
      }
      const dest: string = `${dir}/bg_${Date.now()}.jpg`;
      fs.copyFileSync(src, dest);
      this.bgImageUri = dest;
      await AppPrefs.setString(ctx, 'readerBgImage', dest);
      ToastHelper.short('背景图已设置（下次进入阅读页生效）');
    } catch (raw) {
      ToastHelper.short(`选图失败：${raw}`);
    }
  }

  /** 清除背景图 */
  private async clearBackgroundImage(): Promise<void> {
    try {
      const ctx = getContext(this);
      if (this.bgImageUri.length > 0 && fs.accessSync(this.bgImageUri)) {
        fs.unlinkSync(this.bgImageUri);
      }
      this.bgImageUri = '';
      await AppPrefs.setString(ctx, 'readerBgImage', '');
      ToastHelper.short('已恢复主题纯色背景');
    } catch (raw) {
      ToastHelper.short(`清除失败：${raw}`);
    }
  }

  /**
   * 读取底栏偏好。
   * 读完必须同时写进 AppStorage —— MainTabsPage 用 @StorageLink 监听这两个键，
   * 主框架是路由器栈底常驻页面，改了 preferences 它收不到任何生命周期回调。
   */
  private loadNavPrefs(): void {
    const ctx = getContext(this);
    AppPrefs.getNumber(ctx, 'showBottomNav', 1).then((v: number): void => {
      this.showBottomNav = v !== 0;
      AppStorage.setOrCreate<boolean>('bottomNavVisible', this.showBottomNav);
    }).catch((raw: ESObject): void => {
      console.error('[CustomThemePage] 底栏开关读取失败: ' + `${raw}`);
    });
    AppPrefs.getNumber(ctx, 'bottomNavOpacity', 100).then((v: number): void => {
      this.bottomNavOpacity = v;
      AppStorage.setOrCreate<number>('bottomNavOpacity', this.bottomNavOpacity);
    }).catch((raw: ESObject): void => {
      console.error('[CustomThemePage] 底栏透明度读取失败: ' + `${raw}`);
    });
  }

  /** 底部导航区块 */
  @Builder
  navSection() {
    Column() {
      Text('底部导航')
        .fontSize(HMOS_FONT_BODY_M)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onSurface)
        .width('100%')
        .margin({ bottom: 8 })

      Row() {
        Column() {
          Text('显示底部导航')
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(this.colors.onSurface)
          Text(this.showBottomNav ? '关闭后首页/书架可占满全屏' : '已隐藏，可用手势或返回进入其他页')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: this.showBottomNav })
          .selectedColor(switchSelectedColor(this.colors))
          .switchPointColor(switchPointColor(this.colors))
          .switchStyle(switchStyleFor(this.colors))
          .onChange((on: boolean): void => {
            this.showBottomNav = on;
            // 立即广播：主框架（MainTabsPage）不会重建，只靠 preferences 永远看不到变化
            AppStorage.setOrCreate<boolean>('bottomNavVisible', on);
            AppPrefs.setNumber(getContext(this), 'showBottomNav', on ? 1 : 0)
              .catch((raw: ESObject): void => {
                ToastHelper.short(`保存失败：${raw}`);
              });
          })
      }
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)
      .alignItems(VerticalAlign.Center)

      Row() {
        Text('导航透明度')
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        Text(`${this.bottomNavOpacity}%`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
        Slider({ value: this.bottomNavOpacity, min: 30, max: 100, step: 5 })
          .width(120)
          .margin({ left: 8 })
          .selectedColor(this.colors.primary)
          .trackColor(this.sliderTrack())
          .blockColor(this.colors.primary)
          .enabled(this.showBottomNav)
          .onChange((v: number): void => {
            this.bottomNavOpacity = Math.round(v);
            AppStorage.setOrCreate<number>('bottomNavOpacity', this.bottomNavOpacity);
            AppPrefs.setNumber(getContext(this), 'bottomNavOpacity', this.bottomNavOpacity)
              .catch((raw: ESObject): void => {
                console.error('[CustomThemePage] 底栏透明度保存失败: ' + `${raw}`);
              });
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
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: 12 })
  }

  /** 阅读背景图区块 */
  @Builder
  bgSection() {
    Column() {
      Text('阅读背景图')
        .fontSize(HMOS_FONT_BODY_M)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onSurface)
        .width('100%')
        .margin({ bottom: 8 })

      if (this.bgImageUri.length > 0) {
        Image(this.bgImageUri)
          .width('100%')
          .height(120)
          .objectFit(ImageFit.Cover)
          .borderRadius(HMOS_RADIUS_TAG)
          .margin({ bottom: 8 })
          .opacity((100 - this.bgAlpha) / 100)
      } else {
        Text('当前使用主题纯色背景')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ bottom: 8 })
      }

      Row() {
        Text(this.bgImageUri.length > 0 ? '背景淡化' : '背景淡化（选图后可用）')
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Slider({ value: this.bgAlpha, min: 0, max: 90, step: 5 })
          .width(130)
          .selectedColor(this.colors.primary)
          .trackColor(this.sliderTrack())
          .blockColor(this.colors.primary)
          .enabled(this.bgImageUri.length > 0)
          .onChange((v: number): void => {
            this.bgAlpha = Math.round(v);
            AppPrefs.setNumber(getContext(this), 'readerBgAlpha', this.bgAlpha)
              .catch((raw: ESObject): void => {
                console.error('[CustomThemePage] 背景透明度保存失败: ' + `${raw}`);
              });
          })
      }
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)
      .alignItems(VerticalAlign.Center)

      Row() {
        AppButton({
          label: '选择图片',
          colors: this.colors,
          variant: APP_BTN_PRIMARY,
          sizeTier: APP_BTN_MD,
          onTap: (): void => {
            this.pickBackgroundImage().catch((raw: ESObject): void => {
              ToastHelper.short(`选图失败：${raw}`);
            });
          }
        })
        if (this.bgImageUri.length > 0) {
          AppButton({
            label: '清除',
            colors: this.colors,
            variant: APP_BTN_NEUTRAL,
            sizeTier: APP_BTN_MD,
            marginLeft: 8,
            onTap: (): void => {
              this.clearBackgroundImage().catch((raw: ESObject): void => {
                ToastHelper.short(`清除失败：${raw}`);
              });
            }
          })
        }
      }
      .width('100%')
      .margin({ top: 4 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .borderRadius(HMOS_RADIUS_CARD)
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: 12 })
  }

  /**
   * 材质实时预览。
   *
   * 为什么需要它：这个区块的四个开关原本在真机上**看不出任何变化** ——
   * 它们只影响 `systemMaterial`，而 systemMaterial 生效的位置是 Navigation 标题栏，
   * 标题栏背后是窗口底色（页面内容并不从标题栏下面穿过），玻璃糊的是一片纯色，
   * 调到「极厚」和「关掉」长得一模一样。用户自然会认为「材质不起作用」。
   *
   * 这里用一排色块当底（模拟内容从下面穿过），中间压一条按当前档位渲染的玻璃层：
   * 调强度、关总开关，玻璃的模糊程度当场就能看出来。
   * 玻璃层走 backgroundBlurStyle（自绘组件不在 systemMaterial 的作用域内）。
   */
  @Builder
  materialPreview() {
    Stack({ alignContent: Alignment.Center }) {
      // 底：一排主题色，纯色底是看不出模糊的
      Row() {
        ForEach(this.previewChips, (c: number, i: number) => {
          Column()
            .height('100%')
            .layoutWeight(1)
            .backgroundColor(c)
        }, (c: number, i: number) => `mp-${i}-${c}`)
      }
      .width('100%')
      .height(MATERIAL_PREVIEW_BAND_H)
      .borderRadius(HMOS_RADIUS_BUTTON)
      .clip(true)

      // 玻璃层：档位 / 开关一变，这层的模糊程度立刻跟着变
      Row() {
        Text('玻璃层')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurface)
        Blank()
        Text(`底部导航 · ${this.matToneText()}`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
      }
      .width('100%')
      .height(MATERIAL_PREVIEW_GLASS_H)
      .padding({ left: 12, right: 12 })
      .backgroundColor(this.matGlassTint())
      .backgroundBlurStyle(this.matBlur(), {
        colorMode: this.dark ? ThemeColorMode.DARK : ThemeColorMode.LIGHT,
        scale: 1.0
      })
    }
    .width('100%')
    .margin({ top: 4, bottom: 8 })
  }

  /** 界面材质区块 */
  @Builder
  materialSection() {
    Column() {
      Text('界面材质')
        .fontSize(HMOS_FONT_BODY_M)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onSurface)
        .width('100%')
        .margin({ bottom: 8 })

      Row() {
        Column() {
          Text('启用沉浸材质')
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(this.colors.onSurface)
          // 不再只说「支持/不支持」：材质不生效有 5 个互不相干的原因，
          // diagnose() 会直接点名是哪一层挡住的（设备不支持 / 应用级 DISABLE /
          // 低算力被关 / 该部位单独关了 / 总开关关了）
          Text(this.matDiag())
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: this.matEnabled })
          .selectedColor(switchSelectedColor(this.colors))
          .switchPointColor(switchPointColor(this.colors))
          .switchStyle(switchStyleFor(this.colors))
          .onChange((on: boolean): void => {
            this.matEnabled = on;
            this.persistMaterialPrefs();
          })
      }
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)
      .alignItems(VerticalAlign.Center)

      Row() {
        Text('强度')
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        ForEach(INTENSITY_LABELS, (label: string, i: number) => {
          AppButton({
            label: label,
            colors: this.colors,
            variant: (this.matIntensity === INTENSITY_VALUES[i] ? APP_BTN_PRIMARY : APP_BTN_NEUTRAL),
            sizeTier: APP_BTN_SM,
            marginLeft: 6,
            onTap: (): void => {
              this.matIntensity = INTENSITY_VALUES[i];
              this.persistMaterialPrefs();
            }
          })
        }, (label: string) => `intensity-${label}`)
      }
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)
      .alignItems(VerticalAlign.Center)

      // 预览放在强度下面：调档的即时反馈就在眼前，不用退出页面去看底部导航
      this.materialPreview()

      Row() {
        Column() {
          Text('深色烟熏玻璃')
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(this.colors.onSurface)
          Text('深色主题下额外叠一层深底，提升文字对比')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: this.matDarkGlass })
          .selectedColor(switchSelectedColor(this.colors))
          .switchPointColor(switchPointColor(this.colors))
          .switchStyle(switchStyleFor(this.colors))
          .onChange((on: boolean): void => {
            this.matDarkGlass = on;
            this.persistMaterialPrefs();
          })
      }
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)
      .alignItems(VerticalAlign.Center)

      Row() {
        Column() {
          Text('低算力设备也启用')
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(this.colors.onSurface)
          Text('关闭时低端机直接走纯色，省电')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: this.matLowPower })
          .selectedColor(switchSelectedColor(this.colors))
          .switchPointColor(switchPointColor(this.colors))
          .switchStyle(switchStyleFor(this.colors))
          .onChange((on: boolean): void => {
            this.matLowPower = on;
            this.persistMaterialPrefs();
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
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: 12 })
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  /** 深浅色切换：与原设置页同口径（改档 → 立即换肤 → 落盘 → 同步窗口/系统条） */
  private onDarkModeChange(event: SegmentChangeEvent): void {
    this.darkModeIndex = event.index;
    this.darkTick = this.darkTick + 1;
    this.themeVm.setDarkModeAt(event.index);
    this.themeVm.save();
    // 本页的 dark 必须跟着更新：调色器预览、材质预览的玻璃色（深色走烟熏底）
    // 都是按它算的，不刷新的话切到「强制深色」后预览仍是浅色那一套，
    // 用户会以为「深色烟熏玻璃」这个开关坏了。
    this.dark = this.themeVm.isDark();
    this.refreshPreview();
    // 窗口色模式 + 系统条：不跟上的话「强制深色」只有页面变深，
    // 顶栏材质/状态栏还是浅色（真机反馈的「顶栏底栏不协调」）
    SystemChrome.sync();
    if (event.index === DarkModeSetting.FOLLOW_SYSTEM) {
      // 回到「跟随系统」时上面的 setColorMode(NOT_SET) 是异步生效的，
      // 这一拍读到的还是刚被强制过的色模式（会误判成深色）。
      // 等一拍再按真正的系统配置重算一次，否则从强制深色切回跟随系统会卡在深色。
      setTimeout((): void => {
        this.themeVm.setSystemDark(this.readSystemDark());
        this.themeVm.applyTheme();
        this.dark = this.themeVm.isDark();
        this.refreshPreview();
        this.darkTick = this.darkTick + 1;
        SystemChrome.sync();
      }, 200);
    }
  }

  /** 读 @State 建立依赖，否则 VM 内部字段变化不会刷新「跟随系统 · 当前深色」这类文案 */
  private darkModeSubtitle(): string {
    const tick: number = this.darkTick;
    return tick >= 0 ? this.themeVm.darkModeDetailText() : '';
  }

  /** 深色模式（从设置页「外观」移入，主题页统一承载配色与深浅色） */
  @Builder
  darkModeSection() {
    Column() {
      // 不用 AppListItem：这一行在「切完档位要立刻变颜色」的场景里会被
      // ArkUI 的部分更新漏掉（深色下标题停在浅色皮肤，几乎看不见）。
      // 页内自己画两行文本，读的是本页 @StorageLink 的 colors，刷新一定跟得上。
      Column() {
        Text('深色模式')
          .fontSize(HMOS_FONT_BODY_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onBackground)
          .width('100%')
        Text(this.darkModeSubtitle())
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: 2 })
      }
      .width('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: 12, bottom: 12 })
      .alignItems(HorizontalAlign.Start)
      // 这里原本有一条 1vp 的 outlineVariant 分隔线。
      // 主题页是卡片式布局（区块之间靠留白分组），这条线正好横在副标题与
      // 分段控件之间，看起来像「没对齐的表格边框」——用户报的就是它，去掉。

      Column() {
        SegmentedControl({
          labels: DARK_MODE_LABELS,
          selectedIndex: $darkModeIndex,
          colors: this.colors,
          onChange: (e: SegmentChangeEvent): void => {
            this.onDarkModeChange(e);
          },
        })
      }
      .width('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 10 })
    }
    .width('100%')
    .margin({ bottom: HMOS_GAP_SECTION })
  }

  /** 预设配色色板：原来在设置页「外观」分组，现移入主题页 */
  @Builder
  presetSection() {
    Column() {
      Row() {
        Text('预设配色')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
        Blank()
        Text(`当前：${this.schemeLabel}`)
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.colors.onSurfaceVariant)
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(MD3_RADIUS_FULL)
          .backgroundColor(this.colors.secondaryContainer)
      }
      .width('100%')
      Text('点色块立即切换整套主题（含深色模式）')
        .fontSize(HMOS_FONT_BODY_S)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 2 })
      AppColorPicker({
        selectedColor: $schemeSwatch,
        palette: this.swatchPalette,
        showRecent: false,
        paletteTitle: '10 套预设（点代表色切换）',
        colors: this.colors,
        onSelect: (e: ColorSelectEvent): void => {
          if (e.fromRecent) {
            return;
          }
          // 先落选中态：色块上的勾立刻移过去，不必等换肤算完（点击手感的第一反馈）
          this.schemeSwatch = e.color;
          this.themeVm.setColorSchemeAt(e.index);
          this.themeVm.save();
          // 换肤是同步广播到全应用的，配色名跟着更新；展示名只在这一刻会变
          this.schemeLabel = this.themeVm.colorSchemeDisplayName();
        },
      })
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: HMOS_GAP_SECTION })
  }

  // HarmonyOS 7 标准页面转场：新页淡入并轻微上移，返回时加速淡出
  pageTransition() {
    PageTransitionEnter({ type: RouteType.None, duration: 300, curve: Curve.FastOutSlowIn })
      .opacity(0)
      .translate({ y: 16 })
    PageTransitionExit({ type: RouteType.None, duration: 200, curve: Curve.FastOutSlowIn })
      .opacity(0)
      .translate({ y: -8 })
  }

  build() {
    Stack() {
      Navigation() {
        Column() {

          Scroll() {
            Column() {
              this.darkModeSection()
              this.previewCard()
              this.presetSection()
              this.materialSection()
              this.bgSection()
              this.navSection()
              this.slidersCard()
              this.actionsCard()
              this.listCard()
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
      .title('主题', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.previewModeExpanded) {
        BottomSheet({
          show: true,
          title: '预览明暗',
          sheetHeight: 264,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.previewModeExpanded = false;
          },
        }) {
          this.previewModeSheetContent()
        }
      }
    }
    .width('100%')
    .height('100%')
  }
}
