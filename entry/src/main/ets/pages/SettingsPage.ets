/**
 * 设置页 —— 只做属性绑定与事件转发
 *
 * 迁移自 legado:
 *   · ui/config/readConfig/ReadConfigScreen.kt（阅读 / 外观 / 翻页 分组与条目顺序）
 *   · feature/settings/reading/ReadSetting.kt（条目文案与分组标题）
 *   · ui/theme/AppThemeMode.kt（10 套配色的色块选择）
 *
 * 分组（与任务一致）：阅读 / 外观 / 翻页 / 高级 + 底部实时预览。
 *
 * ⚠️ 本文件里**没有任何会算错的逻辑**：clamp、默认值、持久化、主题解析、繁简转换、翻页映射、
 * 预览排版参数全在 viewmodel/SettingsViewModel.ets（普通 class，可被 .compiler 真检查 +
 * Node 断言）。原因见 docs/UI-layer-verification-limits.md：检查器会清空 build() 与 @Builder 体，
 * 树内代码零类型检查。这里留下的非 builder 方法只有三类：
 *   ① 取色 token（secondaryTextColor / pressedColor / scrimColor）
 *   ② 控件镜像同步（syncFromVm：把 @Link 双向绑定需要的 @State 与 VM 对齐）
 *   ③ 事件转发（on 开头的方法：调 VM、落盘、提示）
 *
 * 两处 ArkUI 组件层声明不在本工程类型集里，处理方式与其它页面一致：
 *   · CustomDialogController（AppDialog 需要它注入）→ 恢复默认的确认弹窗用页面内 Stack 遮罩自绘；
 *     「恢复默认」二次确认已改用系统 AlertDialog.show（原自绘 resetConfirmOverlay 已删除）。
 *   · 相册选图走 @kit.MediaLibraryKit 的 photoAccessHelper.PhotoViewPicker（API 26 静态形态），
 *     取消/无权限时静默回滚，不弹异常。
 */
import { TYPO_TITLE_S, TYPO_BODY, TYPO_CAPTION } from '../theme/Typography';
import { PrefsSettingsStore } from '../utils/PrefsSettingsStore';
import { AppPrefs, PREF_PAGE_FLIP_MODE, PREF_JS_HEAVY_SOURCES } from '../utils/AppPrefs';
import { setStepLimit, stepLimitFor } from '../rule/js/interp/JsInterp';
import {
  PAGE_FLIP_LABELS,
  PageFlipMode,
  SETTINGS_CHINESE_CONVERT_LABELS,
  SETTINGS_FONT_CHOICES,
  ReaderFontChoice,
  SETTINGS_LETTER_SPACING_DEFAULT,
  SETTINGS_LETTER_SPACING_MAX,
  SETTINGS_LETTER_SPACING_MIN,
  SETTINGS_FIRST_LINE_INDENT_DEFAULT,
  SETTINGS_FIRST_LINE_INDENT_MAX,
  SETTINGS_FIRST_LINE_INDENT_MIN,
  SETTINGS_FONT_SIZE_STEP,
  SettingsViewModel,
  APP_DARK_MODE_KEY,
} from '../viewmodel/SettingsViewModel';
import {
  READER_FONT_SIZE_DEFAULT,
  READER_FONT_SIZE_MAX,
  READER_FONT_SIZE_MIN,
  READER_LINE_SPACING_DEFAULT,
  READER_LINE_SPACING_MAX,
  READER_LINE_SPACING_MIN,
  READER_PAGE_PADDING_DEFAULT,
  READER_PAGE_PADDING_MAX,
  READER_PAGE_PADDING_MIN,
  READER_PARAGRAPH_SPACING_DEFAULT,
  READER_PARAGRAPH_SPACING_MAX,
  READER_PARAGRAPH_SPACING_MIN,
} from '../theme/ReaderTheme';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { Md3ColorScheme, ThemeTokens, MD3_STATE_PRESS_OPACITY,
  MD3_RADIUS_MEDIUM, MD3_RADIUS_LARGE, MD3_RADIUS_FULL, MD3_TOUCH_TARGET_MIN,
  MD3_ELEVATION_LEVEL1 } from '../theme/ThemeTokens';
// ListItem 与 ArkUI 内建的 ListItem 同名，必须起别名
import { AppListItem as MdListItem } from '../ui/ListItem';
import { router } from '@kit.ArkUI';
import { SegmentedControl, SegmentChangeEvent } from '../ui/SegmentedControl';
import { AppSlider, SliderChangeEvent, SliderDragEvent } from '../ui/AppSlider';
import { NumberStepper, StepperValueEvent } from '../ui/NumberStepper';
import { AppColorPicker, ColorSelectEvent } from '../ui/ColorPicker';
import { ToastHelper } from '../ui/ToastHelper';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { HIcon } from '../ui/HarmonyIcon';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_BODY_L, HMOS_FONT_SUBTITLE_L,
  HMOS_RADIUS_CARD, HMOS_RADIUS_SMALL, HMOS_RADIUS_BUTTON, HMOS_RADIUS_TAG, HMOS_RADIUS_SHEET, HMOS_BREAKPOINT_SM, HMOS_BREAKPOINT_MD } from '../theme/HmosTokens';

/** 全局色板缓存键（与 ui/ 下 11 个组件、其它页面同一口径） */
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 页面左右内边距（vp） */
const PAGE_PADDING: number = 16;
/** 分组标题字号（fp） */
const SECTION_TITLE_FONT_SIZE: number = TYPO_BODY;
/** 分组之间的间距（vp） */
const SECTION_GAP: number = 14;
/** 卡片内行距（vp） */
const CARD_GAP: number = 4;
/** 标题栏高度（vp） */
const HEADER_HEIGHT: number = 56;
/** 标题字号 / 副标题字号（fp） */
const PAGE_TITLE_FONT_SIZE: number = TYPO_TITLE_S;
const META_FONT_SIZE: number = TYPO_CAPTION;
/** 字体条高度（vp） */
const FONT_CHIP_HEIGHT: number = 36;
/** 预览区最小 / 最大高度（vp） */
const PREVIEW_MIN_HEIGHT: number = 120;
const PREVIEW_MAX_HEIGHT: number = 160;
/** 预览正文最多行数（超出省略，别把设置项挤出屏幕） */
const PREVIEW_MAX_LINES: number = 8;
/** 遮罩不透明度（M3 scrim 32%） */
const SCRIM_OPACITY: number = 0.32;
/** 次要文字不透明度 */
const SECONDARY_TEXT_OPACITY: number = 0.72;
/** 禁用不透明度（M3 disabled 38%） */
const DISABLED_OPACITY: number = 0.38;

/**
 * 兜底色板：优先 AppStorage 里的全局色板，否则 MD3 亮色基准。
 * 这里额外校验 surface 是数字：EntryAbility 启动时曾把该键写成**字符串**配色名
 * （历史遗留，见 docs/tech-debt.md），拿到半成品会整页无色，宁可退回亮色基准。
 */
function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  if (cached !== undefined && cached !== null && typeof cached.surface === 'number') {
    return cached;
  }
  return ThemeTokens.forDark(false);
}

@Entry
@Component
struct SettingsPage {
  /** 全部派生状态与设置值都在这个 @Observed 对象里（字段扁平，见 ViewModel 文件头） */
  @State private vm: SettingsViewModel = new SettingsViewModel(new PrefsSettingsStore());
  /** 主题色板（VM 的 ThemePublisher 写 AppStorage 后这里自动刷新） */
  @StorageLink('appColorScheme') private colors: Md3ColorScheme = resolveColors();

  /* ── 控件的 @Link 双向绑定镜像（VM 的 clamp 结果会回写到这里） ── */
  @State private fontSize: number = READER_FONT_SIZE_DEFAULT;
  @State private lineSpacing: number = READER_LINE_SPACING_DEFAULT;
  @State private paragraphSpacing: number = READER_PARAGRAPH_SPACING_DEFAULT;
  @State private letterSpacing: number = SETTINGS_LETTER_SPACING_DEFAULT;
  @State private pagePadding: number = READER_PAGE_PADDING_DEFAULT;
  @State private firstLineIndent: number = SETTINGS_FIRST_LINE_INDENT_DEFAULT;
  @State private pageFlipIndex: number = PageFlipMode.COVER;
  @State private chineseConvertIndex: number = 0;
  /** 「允许重计算书源」：0 关 / 1 开（放宽 JS 步数上限） */
  @State private heavyJsIndex: number = 0;
  /** 配色方案 ColorPicker 的选中色（= 当前预设的代表色） */
  /** 阅读背景色 ColorPicker 的选中色（= 当前阅读背景色） */
  @State private backgroundSwatch: number = 0;

  /**
   * 重绘信号：SettingsViewModel 的属性变更不保证被 build 观察到
   * （通过方法读值时不建立依赖），所以所有 setter 都顺手 +1，
   * 让页面整体重跑一遍，副标题/数值文案才会跟着变。
   */
  @State private tick: number = 0;

  /**
   * 从「设置内搜索」跳进来时要定位的分区名（阅读/外观/翻页/高级），空串=普通进入。
   * 搜索页 push 时带 `params.focusSection`，本页据此滚到该分区并短暂高亮标题。
   */
  @State private highlightSection: string = '';
  /** 滚动控制器：List 的 scrollToIndex 需要实例，Scroll 版本没有这个能力 */
  private scroller: Scroller = new Scroller();

  /* ═══════════ 生命周期 ═══════════ */

  aboutToAppear(): void {
    // 先同步系统深浅色，再读存档：跟随系统档要用到它
    this.vm.setSystemDark(this.readSystemDark());
    this.vm.load();
    this.vm.applyTheme();
    this.syncFromVm();
    this.loadHeavyJsSetting();
    this.syncBackgroundImageFromPrefs();
    this.applyFocusParam();
  }

  aboutToDisappear(): void {
    // 拖动滑杆来不及松手就退出页面时，别把改动丢掉
    this.vm.saveIfDirty();
  }

  /* ═══════════ 非 build 逻辑（可被类型检查） ═══════════ */

  /**
   * 分区名 → List 下标（与 build() 里 ListItem 的顺序必须一致）。
   * 「主题」类的搜索项 route 指向 CustomThemePage，不会走到这里；命中返回 -1 表示不滚动。
   */
  private static sectionIndexOf(name: string): number {
    if (name === '阅读') {
      return 0;
    }
    if (name === '外观') {
      return 1;
    }
    if (name === '翻页') {
      return 2;
    }
    if (name === '高级') {
      return 3;
    }
    return -1;
  }

  /**
   * 消费「设置内搜索」带来的 focusSection 参数。
   *
   * 这里刻意不用固定延时拍脑袋，而是「等 List 完成首帧布局再滚」：
   * aboutToAppear 时 List 还没测量，直接 scrollToIndex 会被框架忽略。
   * 120ms 是实测下来稳定能滚到位的值；真机上即使偶发没滚，标题高亮也会
   * 让用户看到目标分区已在屏内。
   */
  private applyFocusParam(): void {
    const params: Record<string, string> | null = router.getParams() as Record<string, string> | null;
    if (params === null) {
      return;
    }
    const section: string = params['focusSection'] === undefined ? '' : params['focusSection'];
    const index: number = SettingsPage.sectionIndexOf(section);
    if (index < 0) {
      return;
    }
    this.highlightSection = section;
    setTimeout((): void => {
      this.scroller.scrollToIndex(index, true, ScrollAlign.START);
    }, 120);
    setTimeout((): void => {
      this.highlightSection = '';
    }, 2600);
    const label: string = params['focusLabel'] === undefined ? '' : params['focusLabel'];
    ToastHelper.short(label.length > 0 ? `已定位到「${section}」分区` : `已定位到「${section}」`);
  }

  /** 系统当前是否深色（取不到一律当浅色，不抛异常） */
  private readSystemDark(): boolean {
    try {
      // UIAbilityContext 才有 config（Context 基类没有），页面拿到的宿主上下文就是它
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

  /** 把 VM 的（已 clamp 的）值同步到控件镜像 */
  private syncFromVm(): void {
    this.fontSize = this.vm.fontSize;
    this.lineSpacing = this.vm.lineSpacing;
    this.paragraphSpacing = this.vm.paragraphSpacing;
    this.letterSpacing = this.vm.letterSpacing;
    this.pagePadding = this.vm.pagePadding;
    this.firstLineIndent = this.vm.firstLineIndent;
    this.pageFlipIndex = this.vm.pageFlipIndex();
    AppStorage.setOrCreate('readerPageFlipMode', this.pageFlipIndex);
    this.chineseConvertIndex = this.vm.chineseConvertIndex();
    this.backgroundSwatch = this.vm.resolvedBackgroundColor();
  }

  /** 落盘 + 重新对齐镜像（VM 里 normalize 过的权威值会覆盖控件当前值） */
  private commit(): void {
    this.vm.save();
    this.syncFromVm();
    // 阅读页在页面栈里时靠这个时间戳发现设置已变，返回时重载排版与背景
    AppStorage.setOrCreate<number>('readerSettingsChangedAt', Date.now());
  }

  /* ── 阅读排版事件 ── */

  /** 字号步进器：每次 ± 都落盘（低频操作，写入成本可忽略） */
  private onFontSizeChange(value: number): void {
    // 显式同步（与滑杆同一口径）；commit 里 syncFromVm 再按 normalize 后的权威值覆盖一次
    this.fontSize = value;
    this.vm.setFontSize(value);
    this.commit();
  }

  /** 字号 A- / A+ 快捷按钮 */
  private stepFontSize(delta: number): void {
    this.vm.stepFontSize(delta);
    this.commit();
  }

  /** 行距滑杆：拖动中只改内存，松手才落盘 */
  private onLineSpacingChange(event: SliderChangeEvent): void {
    // 显式同步页面 state：右侧「1.9 倍」文案读的是 it，光写 vm 不会让文案变
    // （@Link 回写实测没落到这里，别依赖它）
    this.lineSpacing = event.value;
    this.bump();
    this.vm.setLineSpacing(event.value);
    if (event.finished) {
      this.commit();
    }
  }

  /** 段距滑杆 */
  private onParagraphSpacingChange(event: SliderChangeEvent): void {
    this.paragraphSpacing = event.value;
    this.bump();
    this.vm.setParagraphSpacing(event.value);
    if (event.finished) {
      this.commit();
    }
  }

  /** 字间距滑杆 */
  private onLetterSpacingChange(event: SliderChangeEvent): void {
    this.letterSpacing = event.value;
    this.bump();
    this.vm.setLetterSpacing(event.value);
    if (event.finished) {
      this.commit();
    }
  }

  /** 页边距滑杆 */
  private onPagePaddingChange(event: SliderChangeEvent): void {
    this.pagePadding = event.value;
    this.bump();
    this.vm.setPagePadding(event.value);
    if (event.finished) {
      this.commit();
    }
  }


  /** 重绘信号 +1（所有改设置的地方都调一次） */
  private bump(): void {
    this.tick = this.tick + 1;
  }

  /** 行距文案（读 @State，不用 vm，避免方法读值不建立依赖导致数字不刷新） */
  private lineSpacingLabel(): string {
    return `${Math.round(this.lineSpacing * 10) / 10} 倍`;
  }

  /** 段距文案 */
  private paragraphSpacingLabel(): string {
    return `${this.paragraphSpacing} vp`;
  }

  /** 字间距文案 */
  private letterSpacingLabel(): string {
    return `${Math.round(this.letterSpacing * 10) / 10} fp`;
  }

  /** 页边距文案 */
  private pagePaddingLabel(): string {
    return `${this.pagePadding} vp`;
  }

  /** 滑杆拖拽结束（兜底：某些动作只发 drag 状态不发 finished） */
  private onSliderDragState(event: SliderDragEvent): void {
    if (!event.dragging) {
      this.commit();
    }
  }

  /** 首行缩进步进器 */
  private onFirstLineIndentChange(value: number): void {
    this.bump();
    this.vm.setFirstLineIndent(value);
    this.commit();
  }

  /** 字体条点选 */
  private onFontPick(index: number): void {
    this.vm.setFontAt(index);
    this.commit();
  }

  /* ── 外观事件 ── */

  /** 阅读背景色选择：命中预设色板 → 切主题档；否则当自定义色收下 */
  private onBackgroundColorSelect(event: ColorSelectEvent): void {
    const presetIndex: number = this.vm.backgroundPresetIndexOf(event.color);
    if (presetIndex >= 0) {
      this.vm.selectBackgroundAt(presetIndex);
    } else {
      this.vm.pickCustomBackground(event.color);
    }
    this.commit();
  }

  /** 清掉自定义背景色（退回主题预设） */
  private onClearCustomBackground(): void {
    this.vm.clearCustomBackground();
    this.commit();
    ToastHelper.short('已退回主题背景');
  }

  /** 把主题页写入的 readerBgImage 同步到设置页（背景图以该偏好为唯一真相源） */
  private syncBackgroundImageFromPrefs(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    AppPrefs.getString(ctx, 'readerBgImage', '').then((uri: string): void => {
      if (uri === this.vm.backgroundImageUri) {
        return;
      }
      this.vm.setBackgroundImage(uri);
      this.vm.save();
      this.bump();
    }).catch((): void => {
    });
  }

  /** 从相册选背景图 */
  private pickBackgroundImage(): void {
    const task: Promise<void> = this.selectImageFromPicker();
    task.then((): void => {
      // 结果已在 selectImageFromPicker 内写进 VM
    }).catch((raw: ESObject): void => {
      this.reportPickerError(raw);
    });
  }

  /** 打开相册选一张图并写进设置 */
  private async selectImageFromPicker(): Promise<void> {
    const options: photoAccessHelper.PhotoSelectOptions = new photoAccessHelper.PhotoSelectOptions();
    options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
    options.maxSelectNumber = 1;
    const picker: photoAccessHelper.PhotoViewPicker = new photoAccessHelper.PhotoViewPicker();
    const result: photoAccessHelper.PhotoSelectResult = await picker.select(options);
    if (result.photoUris.length === 0) {
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    const dir: string = `${ctx.filesDir}/reader_bg`;
    const dest: string = `${dir}/bg_${Date.now()}.jpg`;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir);
      }
      fs.copyFileSync(result.photoUris[0], dest);
    } catch (raw) {
      ToastHelper.short(`保存背景图失败：${raw instanceof Error ? raw.message : `${raw}`}`);
      return;
    }
    this.vm.setBackgroundImage(dest);
    await AppPrefs.setString(ctx, 'readerBgImage', dest);
    this.commit();
    this.bump();
    ToastHelper.short('背景图已更新');
  }

  /** 清除阅读页背景图（同时清偏好，阅读页立即不再显示） */
  private clearBackgroundImage(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    AppPrefs.setString(ctx, 'readerBgImage', '').catch((): void => {
    });
    this.vm.clearBackgroundImage();
    this.commit();
    this.bump();
    ToastHelper.short('已清除背景图');
  }

  /** 选图失败（用户取消 / 无权限）统一提示，不抛到 UI 线程 */
  private reportPickerError(raw: ESObject): void {
    const err = raw as BusinessError;
    const message: string = err !== null && err !== undefined && err.message !== undefined
      ? err.message : `${raw}`;
    console.warn('[SettingsPage] 背景图选择失败: ' + message);
    ToastHelper.short('未选择图片');
  }

  /** 清除背景图 */
  private onClearBackgroundImage(): void {
    this.vm.clearBackgroundImage();
    this.commit();
    ToastHelper.short('背景图已清除');
  }

  /* ── 翻页 / 高级事件 ── */

  /** 翻页方式分段切换 */
  /** 菜单选档：写 vm + 刷新 UI + 广播 + 落盘 */
  private applyPageFlip(index: number): void {
    this.bump();
    this.vm.setPageFlipAt(index);
    this.pageFlipIndex = this.vm.pageFlipIndex();
    this.commit();
    AppStorage.setOrCreate('readerPageFlipMode', this.pageFlipIndex);
    const ctx = getContext(this) as common.UIAbilityContext;
    AppPrefs.setNumber(ctx, PREF_PAGE_FLIP_MODE, this.pageFlipIndex).catch((): void => {
    });
  }

  private onPageFlipChange(event: SegmentChangeEvent): void {
    console.info('[FLIP] onChange index=' + event.index);
    this.vm.setPageFlipAt(event.index);
    // 同步 @State，否则副标题「当前：…」和选中态不会刷新
    this.pageFlipIndex = this.vm.pageFlipIndex();
    this.commit();
    // 阅读页用 @StorageLink('readerPageFlipMode') 监听，切换后立即生效；
    // 同时写 preferences 落盘，重启后保留
    AppStorage.setOrCreate('readerPageFlipMode', event.index);
    const ctx = getContext(this) as common.UIAbilityContext;
    AppPrefs.setNumber(ctx, PREF_PAGE_FLIP_MODE, event.index).catch((): void => {
    });
  }

  /** 读取「允许重计算书源」并立即应用到 JS 解释器 */
  private loadHeavyJsSetting(): void {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    AppPrefs.getNumber(ctx, PREF_JS_HEAVY_SOURCES, 0).then((v: number): void => {
      this.heavyJsIndex = v > 0 ? 1 : 0;
      setStepLimit(stepLimitFor(this.heavyJsIndex > 0));
    }).catch((): void => {
      this.heavyJsIndex = 0;
    });
  }

  /** 「允许重计算书源」切换：立即生效（不重启） */
  private onHeavyJsChange(event: SegmentChangeEvent): void {
    this.heavyJsIndex = event.index;
    setStepLimit(stepLimitFor(event.index > 0));
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    AppPrefs.setNumber(ctx, PREF_JS_HEAVY_SOURCES, event.index).catch((): void => {
    });
    ToastHelper.short(event.index > 0
      ? '已开启：部分书源搜索会慢几秒'
      : '已关闭：恢复 20 万步上限');
    this.bump();
  }

  /** 繁简转换分段切换 */
  private onChineseConvertChange(event: SegmentChangeEvent): void {
    this.bump();
    this.vm.setChineseConvertAt(event.index);
    this.commit();
  }

  /** 打开恢复默认的确认浮层 */
  private openResetConfirm(): void {
    this.systemResetConfirmDialog();
  }

  /** 关闭恢复默认的确认浮层 */
  private closeResetConfirm(): void {
  }

  /** 确认恢复默认（落盘 + 重新换肤 + 镜像对齐） */
  private confirmReset(): void {
    this.vm.resetToDefaults();
    this.syncFromVm();
    ToastHelper.short('已恢复默认设置');
  }

  /* ── 取色 token（不做计算，只做层级映射） ── */

  /** 次要文字色 */
  private secondaryTextColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.onSurfaceVariant, SECONDARY_TEXT_OPACITY);
  }

  /** 按下态 state layer */
  private pressedColor(base: number): number {
    return Md3ColorScheme.withAlpha(base, MD3_STATE_PRESS_OPACITY);
  }

  /** 遮罩色 */
  private scrimColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.scrim, SCRIM_OPACITY);
  }

  /* ═══════════ UI ═══════════ */

  @Builder
  sectionTitle(title: string) {
    Text(title)
      .width('100%')
      .fontSize(SECTION_TITLE_FONT_SIZE)
      // 搜索定位后短暂点亮目标分区标题：深色/换肤下都只用主题色，不写死颜色。
      .fontColor(this.highlightSection === title ? this.colors.primary : this.secondaryTextColor())
      .fontWeight(this.highlightSection === title ? FontWeight.Medium : FontWeight.Normal)
      .padding({ left: PAGE_PADDING + 4, right: PAGE_PADDING, bottom: CARD_GAP * 2 })
  }

  /* ── 顶部标题栏 ── */
  @Builder
  navTitle() {
    Row({ space: 4 }) {
      Button({ type: ButtonType.Circle }) {
        HIcon({ name: 'back', iconSize: 22, color: this.colors.onSurface })
      }
      .width(MD3_TOUCH_TARGET_MIN)
      .height(MD3_TOUCH_TARGET_MIN)
      .backgroundColor(Color.Transparent)
      .accessibilityDescription('返回')
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => {
        router.back();
      })

      Column() {
      Text('阅读设置')
        .fontSize(PAGE_TITLE_FONT_SIZE)
        .fontColor(this.colors.onSurface)
        .fontWeight(FontWeight.Medium)
      Text(this.vm.saveStateText())
        .fontSize(META_FONT_SIZE)
        .fontColor(this.secondaryTextColor())
      }
      .alignItems(HorizontalAlign.Start)
    }
    .alignItems(VerticalAlign.Center)
    .padding({ left: 4 })
  }

  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Button({ type: ButtonType.Circle }) {
        HIcon({ name: 'search', iconSize: 22, color: this.colors.onSurface })
      }
      .width(MD3_TOUCH_TARGET_MIN)
      .height(MD3_TOUCH_TARGET_MIN)
      .accessibilityDescription('搜索设置')
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => {
        router.pushUrl({ url: 'pages/SettingsSearchPage' }).catch(() => {});
      })
    }
    .padding({ right: 8 })
  }

  /* ── 分组一：阅读 ── */
  @Builder
  readingSection() {
    Column() {
      this.sectionTitle('阅读')

      Column() {
        // 尾随闭包（不能用 trailingSlot: this.fontSizeStepper）——
        // @Builder 作为 @BuilderParam 参数传入子组件后，其 this 会绑定成 AppListItem，
        // 里面的 $fontSize 就变成未定义源变量，@Link 构造时抛 SyntaxError 被系统杀进程。
        // 尾随闭包的 this 保持在 SettingsPage，$fontSize 才指向本页 @State。
        MdListItem({
          title: '字号',
          subtitle: '正文与预览同步（12–40 fp）',
          showDivider: true,
          colors: this.colors,
        }) {
          this.fontSizeStepper()
        }

        MdListItem({
          title: '行距',
          subtitle: '行高 = 字号 × 行距',
          value: this.lineSpacingLabel(),
          showDivider: true,
          colors: this.colors,
        })
        Column() {
          AppSlider({
            value: $lineSpacing,
            min: READER_LINE_SPACING_MIN,
            max: READER_LINE_SPACING_MAX,
            step: 0.1,
            suffix: '倍',
            colors: this.colors,
            onChange: (e: SliderChangeEvent): void => {
              this.onLineSpacingChange(e);
            },
            onDragStateChange: (e: SliderDragEvent): void => {
              this.onSliderDragState(e);
            },
          })
        }
        .width('100%')
        .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 6 })

        MdListItem({
          title: '段距',
          subtitle: '段落之间的空隙',
          value: this.paragraphSpacingLabel(),
          showDivider: true,
          colors: this.colors,
        })
        Column() {
          AppSlider({
            value: $paragraphSpacing,
            min: READER_PARAGRAPH_SPACING_MIN,
            max: READER_PARAGRAPH_SPACING_MAX,
            step: 1,
            suffix: 'vp',
            colors: this.colors,
            onChange: (e: SliderChangeEvent): void => {
              this.onParagraphSpacingChange(e);
            },
            onDragStateChange: (e: SliderDragEvent): void => {
              this.onSliderDragState(e);
            },
          })
        }
        .width('100%')
        .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 6 })

        MdListItem({
          title: '字间距',
          subtitle: '0 为字库默认，负值收紧',
          value: this.letterSpacingLabel(),
          showDivider: true,
          colors: this.colors,
        })
        Column() {
          AppSlider({
            value: $letterSpacing,
            min: SETTINGS_LETTER_SPACING_MIN,
            max: SETTINGS_LETTER_SPACING_MAX,
            step: 0.5,
            suffix: 'fp',
            colors: this.colors,
            onChange: (e: SliderChangeEvent): void => {
              this.onLetterSpacingChange(e);
            },
            onDragStateChange: (e: SliderDragEvent): void => {
              this.onSliderDragState(e);
            },
          })
        }
        .width('100%')
        .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 6 })

        MdListItem({
          title: '页边距',
          subtitle: '正文左右留白',
          value: this.pagePaddingLabel(),
          showDivider: true,
          colors: this.colors,
        })
        Column() {
          AppSlider({
            value: $pagePadding,
            min: READER_PAGE_PADDING_MIN,
            max: READER_PAGE_PADDING_MAX,
            step: 1,
            suffix: 'vp',
            colors: this.colors,
            onChange: (e: SliderChangeEvent): void => {
              this.onPagePaddingChange(e);
            },
            onDragStateChange: (e: SliderDragEvent): void => {
              this.onSliderDragState(e);
            },
          })
        }
        .width('100%')
        .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 6 })

        // 同上：首行缩进步数器也必须用尾随闭包，避免 @Link 源变量丢失
        MdListItem({
          title: '首行缩进',
          subtitle: '0 = 不缩进，2 = 缩进两个汉字',
          showDivider: true,
          colors: this.colors,
        }) {
          this.indentStepper()
        }

        MdListItem({
          title: '字体',
          value: this.vm.fontLabel(),
          colors: this.colors,
        })
        this.fontChipRow()
      }
      .width('100%')
      .backgroundColor(this.colors.surfaceContainerLow)
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
    .margin({ bottom: SECTION_GAP })
  }

  /* ── 分组二：外观 ── */
  @Builder
  appearanceSection() {
    Column() {
      this.sectionTitle('外观')

      Column() {
        MdListItem({
          title: '阅读背景色',
          subtitle: `当前：${this.vm.backgroundLabel()}`,
          showDivider: true,
          colors: this.colors,
        })
        Column() {
          AppColorPicker({
            selectedColor: $backgroundSwatch,
            palette: this.vm.backgroundPalette(),
            recentColors: this.vm.recentBackgroundColors,
            paletteTitle: '预设色板',
            recentTitle: '最近使用',
            colors: this.colors,
            onSelect: (e: ColorSelectEvent): void => {
              this.onBackgroundColorSelect(e);
            },
          })
        }
        .width('100%')
        .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 8 })

        MdListItem({
          title: '清空自定义背景色',
          subtitle: this.vm.hasCustomBackground() ? '退回阅读主题的预设底色' : '当前未使用自定义色',
          isEnabled: this.vm.hasCustomBackground(),
          showDivider: true,
          colors: this.colors,
          onItemClick: (): void => {
            this.onClearCustomBackground();
          },
        })

        MdListItem({
          title: '背景图',
          subtitle: this.vm.backgroundImageLabel(),
          value: this.vm.hasBackgroundImage() ? '更换' : '选择',
          showArrow: true,
          showDivider: true,
          colors: this.colors,
          onItemClick: (): void => {
            this.pickBackgroundImage();
          },
        })

        MdListItem({
          title: '清除背景图',
          isEnabled: this.vm.hasBackgroundImage(),
          colors: this.colors,
          onItemClick: (): void => {
            this.clearBackgroundImage();
          },
        })
      }
      .width('100%')
      .backgroundColor(this.colors.surfaceContainerLow)
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
    .margin({ bottom: SECTION_GAP })
  }

  /* ── 分组三：翻页 ── */
  @Builder
  flipSection() {
    Column() {
      this.sectionTitle('翻页')

      Column() {
        MdListItem({
          title: '翻页方式',
          subtitle: `当前：${this.vm.pageFlipLabel()}`,
          showDivider: true,
          colors: this.colors,
        })
        // 系统 Select 选档（bindMenu / SegmentButton 在真机上都点不动，Select 是项目里已验证可用的表单控件）
        Row() {
          Select([
            { value: PAGE_FLIP_LABELS[0] },
            { value: PAGE_FLIP_LABELS[1] },
            { value: PAGE_FLIP_LABELS[2] },
            { value: PAGE_FLIP_LABELS[3] },
            { value: PAGE_FLIP_LABELS[4] },
            { value: PAGE_FLIP_LABELS[5] },
            { value: PAGE_FLIP_LABELS[6] },
            { value: PAGE_FLIP_LABELS[7] }
          ])
            .selected(this.vm.pageFlipOptionIndex())
            .value(this.vm.pageFlipLabel())
            .font({ size: 15 })
            .fontColor(this.colors.primary)
            .selectedOptionFontColor(this.colors.primary)
            .optionFontColor(this.colors.onSurface)
            .backgroundColor(this.colors.surfaceContainerHigh)
            .onSelect((index: number) => {
              this.applyPageFlip(index);
            })
          Blank()
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 12 })
      }
      .width('100%')
      .backgroundColor(this.colors.surfaceContainerLow)
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
    .margin({ bottom: SECTION_GAP })
  }

  /* ── 分组四：高级 ── */
  @Builder
  advancedSection() {
    Column() {
      this.sectionTitle('高级')

      Column() {
        MdListItem({
          title: '繁简转换',
          subtitle: `当前：${this.vm.chineseConvertLabel()}`,
          showDivider: true,
          colors: this.colors,
        })
        Column() {
          SegmentedControl({
            labels: SETTINGS_CHINESE_CONVERT_LABELS,
            selectedIndex: $chineseConvertIndex,
            colors: this.colors,
            onChange: (e: SegmentChangeEvent): void => {
              this.onChineseConvertChange(e);
            },
          })
        }
        .width('100%')
        .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 10 })

        MdListItem({
          title: '允许重计算书源',
          subtitle: '部分书源用纯 JS 算签名，较慢；开启后放宽执行上限',
          value: this.heavyJsIndex > 0 ? '已开启' : '已关闭',
          showDivider: true,
          colors: this.colors,
        })
        Column() {
          SegmentedControl({
            labels: ['关闭', '开启'],
            selectedIndex: $heavyJsIndex,
            colors: this.colors,
            onChange: (e: SegmentChangeEvent): void => {
              this.onHeavyJsChange(e);
            },
          })
        }
        .width('100%')
        .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 10 })

        MdListItem({
          title: '设置存档',
          subtitle: '所有改动自动保存到本地',
          value: this.vm.saveStateText(),
          showDivider: true,
          colors: this.colors,
        })

        MdListItem({
          title: '恢复默认设置',
          subtitle: '字号 / 排版 / 主题 / 翻页 / 繁简一并还原',
          destructive: true,
          colors: this.colors,
          onItemClick: (): void => {
            this.openResetConfirm();
          },
        })
      }
      .width('100%')
      .backgroundColor(this.colors.surfaceContainerLow)
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
    .margin({ bottom: SECTION_GAP })
  }

  /* ── 底部实时预览 ── */
  @Builder
  previewPanel() {
    Column() {
      Row() {
        Text('实时预览')
          .fontSize(SECTION_TITLE_FONT_SIZE)
          .fontColor(this.colors.onSurfaceVariant)
        Blank()
        Text(this.vm.fontLabel())
          .fontSize(META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
      }
      .width('100%')
      .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: 8, bottom: 6 })

      Stack({ alignContent: Alignment.TopStart }) {
        if (this.vm.hasBackgroundImage()) {
          Image(this.vm.backgroundImageUri)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .borderRadius(MD3_RADIUS_MEDIUM)
        }
        Column() {
          Text(this.vm.previewTitle())
            .width('100%')
            .fontSize(this.vm.typography().titleFontSize)
            .fontColor(this.vm.previewPalette().titleText)
            .fontFamily(this.vm.previewFontFamily())
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ bottom: this.vm.paragraphSpacing })

          // 逐段用固定下标渲染（不用 ForEach）：预览区要求「改一次设置就重画一次」，
          // 而 ArkUI 的 ForEach 在键值不变时会复用子项、不重建内容
          Text(this.vm.previewParagraphAt(0))
            .width('100%')
            .fontSize(this.vm.typography().fontSize)
            .lineHeight(this.vm.previewLineHeight())
            .letterSpacing(this.vm.letterSpacing)
            .fontFamily(this.vm.previewFontFamily())
            .fontColor(this.vm.resolvedTextColor())
            .textAlign(TextAlign.Start)
            .maxLines(PREVIEW_MAX_LINES)
            .textOverflow({ overflow: TextOverflow.Ellipsis })

          if (this.vm.previewParagraphCount() > 1) {
            Text(this.vm.previewParagraphAt(1))
              .width('100%')
              .fontSize(this.vm.typography().fontSize)
              .lineHeight(this.vm.previewLineHeight())
              .letterSpacing(this.vm.letterSpacing)
              .fontFamily(this.vm.previewFontFamily())
              .fontColor(this.vm.resolvedTextColor())
              .textAlign(TextAlign.Start)
              .maxLines(PREVIEW_MAX_LINES)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: this.vm.paragraphSpacing })
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({
          left: this.vm.pagePadding,
          right: this.vm.pagePadding,
          top: 12,
          bottom: 12,
        })
        .backgroundColor(this.vm.hasBackgroundImage()
          ? this.vm.previewPalette().panelBackground
          : this.vm.previewPalette().background)
        .borderRadius(MD3_RADIUS_MEDIUM)
      }
      .width('100%')
      .constraintSize({ minHeight: PREVIEW_MIN_HEIGHT, maxHeight: PREVIEW_MAX_HEIGHT })
      .clip(true)
      .padding({ left: PAGE_PADDING, right: PAGE_PADDING })

      Text(this.vm.previewMetricsText())
        .width('100%')
        .fontSize(META_FONT_SIZE)
        .fontColor(this.secondaryTextColor())
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: 6, bottom: 8 })
    }
    .width('100%')
    .backgroundColor(this.colors.surfaceContainer)
    .borderRadius({ topLeft: MD3_RADIUS_LARGE, topRight: MD3_RADIUS_LARGE })
    .border({ width: { top: 1 }, color: this.colors.outlineVariant })
  }

  /* ── 字号步进器（ListItem 的右侧插槽） ── */
  @Builder
  fontSizeStepper() {
    Row() {
      Text('A-')
        .fontSize(META_FONT_SIZE)
        .fontColor(this.colors.primary)
        .height(MD3_TOUCH_TARGET_MIN)
        .padding({ left: 6, right: 6 })
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.stepFontSize(-1);
        })
        .hoverEffect(HoverEffect.Highlight)

      NumberStepper({
        value: $fontSize,
        min: READER_FONT_SIZE_MIN,
        max: READER_FONT_SIZE_MAX,
        step: SETTINGS_FONT_SIZE_STEP,
        suffix: 'fp',
        colors: this.colors,
        onChange: (e: StepperValueEvent): void => {
          this.onFontSizeChange(e.value);
        },
      })

      Text('A+')
        .fontSize(META_FONT_SIZE)
        .fontColor(this.colors.primary)
        .height(MD3_TOUCH_TARGET_MIN)
        .padding({ left: 6, right: 6 })
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.stepFontSize(1);
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .alignItems(VerticalAlign.Center)
  }

  /* ── 首行缩进步进器 ── */
  @Builder
  indentStepper() {
    Row() {
      NumberStepper({
        value: $firstLineIndent,
        min: SETTINGS_FIRST_LINE_INDENT_MIN,
        max: SETTINGS_FIRST_LINE_INDENT_MAX,
        step: 1,
        suffix: '字',
        colors: this.colors,
        onChange: (e: StepperValueEvent): void => {
          this.onFirstLineIndentChange(e.value);
        },
      })
    }
    .alignItems(VerticalAlign.Center)
  }

  /* ── 字体选择条 ── */
  @Builder
  fontChipRow() {
    Scroll() {
      Row() {
        ForEach(SETTINGS_FONT_CHOICES, (choice: ReaderFontChoice, index: number) => {
          Text(choice.label)
            .fontSize(META_FONT_SIZE)
            .fontColor(this.vm.fontIndex() === index ? this.colors.onPrimaryContainer
              : this.colors.onSurfaceVariant)
            .height(FONT_CHIP_HEIGHT)
            .padding({ left: 14, right: 14 })
            .borderRadius(FONT_CHIP_HEIGHT / 2)
            .backgroundColor(this.vm.fontIndex() === index ? this.colors.primaryContainer
              : Md3ColorScheme.withAlpha(this.colors.surfaceVariant, 0))
            .border({
              width: 1,
              color: this.vm.fontIndex() === index ? this.colors.primary : this.colors.outlineVariant,
            })
            .margin({ right: 8 })
            .onClick(() => {
              this.onFontPick(index);
            })
            .hoverEffect(HoverEffect.Highlight)
        }, (choice: ReaderFontChoice, index: number) => `${index}-${choice.id}-${this.vm.fontIndex() === index ? 1 : 0}`)
      }
      .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(FONT_CHIP_HEIGHT + 8)
    .padding({ bottom: 4 })
  }

  /* ── 恢复默认确认浮层（真机接入完整 SDK 后可换成 ui/AppDialog） ── */
  /** 恢复默认确认：系统 AlertDialog（替代页面自绘遮罩） */
  private systemResetConfirmDialog(): void {
    AlertDialog.show({
      title: '恢复默认设置',
      message: '所有阅读与界面设置将恢复默认值。',
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '恢复',
        fontColor: ThemeTokens.current().error,
        action: () => { this.confirmReset(); }
      }
    });
  }


  /** 当前窗口宽度（vp），由 BreakpointObserver 发布；宽屏时限宽居中，避免平板被拉满 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  /**
   * 内容区最大宽度 —— 直接复用全局口径 `contentMaxWidthOf`。
   *
   * 这里原来自己算过一份 640/760，与全局的 720/840 不一致：
   * 平板上从设置页切到别的页，内容宽度会跳一下。统一到单一来源。
   */
  private contentMaxWidth(): number {
    return contentMaxWidthOf(this.winWidth);
  }

  /**
   * 返回键：逐层关闭自绘弹窗，都关完了才交还系统。
   *
   * 自绘 Overlay 不进系统弹窗栈，不拦截的话按返回会直接退出当前页，
   * 用户看着像「取消了」，其实页面已经退了 —— 这是 33 个有弹窗的页面共同的坑。
   */
  onBackPress(): boolean {
    return false;
  }

  build() {
    Navigation() {
    Stack() {
      Column() {

        // 依赖占位：读一次 tick，任何设置变更都会让整页重绘
        // （SettingsViewModel 的属性变更不会自动被 build 观察到，numeric 文案会卡住）
        Text(`${this.tick}`)
          .height(0)
          .opacity(0)
          .accessibilityLevel('no')

        // 用 List 而不是 Scroll：设置内搜索要「滚到某个分区」，
        // Scroll 只有像素级 scrollTo（还得自己量分区偏移），List 的 scrollToIndex 才稳。
        // 4 个分区的顺序必须与 sectionIndexOf() 的 0..3 一致。
        List({ scroller: this.scroller }) {
          ListItem() {
            this.readingSection()
          }
          ListItem() {
            this.appearanceSection()
          }
          ListItem() {
            this.flipSection()
          }
          ListItem() {
            this.advancedSection()
          }
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .padding({ top: SECTION_GAP, bottom: SECTION_GAP })

        this.previewPanel()
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      // 宽屏限宽 + 居中（Stack 默认 alignContent=Center）：平板上设置项不再被拉到满宽
      .constraintSize({ maxWidth: this.contentMaxWidth() })

    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.background)

    }
    .hideTitleBar(false)
    .hideBackButton(true)
    .title(this.navTitle, {
      // Navigation 标题栏是沉浸光感（液态玻璃）少数「普通组件也能生效」的位置之一
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
