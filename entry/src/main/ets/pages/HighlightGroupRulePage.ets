/**
 * 正文高亮规则 / 标签分组规则（对照上游 ui/book/highlightTagRule + 分组规则）。
 *
 * 与已有的「标签规则」页（pages/HighlightTagRulePage → highlightTagRules 表）**不是一回事**：
 *   · 标签规则     = 给书打哪些标签（已实现）
 *   · 本页高亮规则 = 正文里匹配到某段文字时用哪种样式显示（highlightRules 表，41 列）
 *   · 本页分组规则 = 书带某类标签时自动归入哪个分组（tag_group_rules 表）
 * 后两张表此前只有 DDL 与实体类，既没 DAO 也没页面，等于用户设不了。
 *
 * 高级样式（SVG 下划线、背景图/九宫格、夜间色）在数据层完整，本页「高级样式」折叠区已逐项暴露；
 * 未在 UI 暴露的剩余列：自定义字体路径、段落间距、命中段长度偏移（可后续按同一折叠区扩展）。
 */
import { HIcon } from '../ui/HarmonyIcon';
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import {
  HighlightRuleDao, TagGroupRuleDao, groupNameOfTags, toTagRuleSpecs, TagRuleSpec
 } from '../data/dao/RuleStyleDao';
import { HighlightRule, HIGHLIGHT_TARGET_ALL, HIGHLIGHT_TARGET_TITLE, HIGHLIGHT_TARGET_BODY,
  HIGHLIGHT_UNDERLINE_NONE, HIGHLIGHT_UNDERLINE_SOLID, HIGHLIGHT_UNDERLINE_DASHED,
  HIGHLIGHT_UNDERLINE_WAVY, HIGHLIGHT_UNDERLINE_DOUBLE, HIGHLIGHT_UNDERLINE_SVG,
  HIGHLIGHT_UNDERLINE_STRIKE, HIGHLIGHT_UNDERLINE_GLOW,
  HIGHLIGHT_BG_FIT_TILE, HIGHLIGHT_BG_FIT_STRETCH, HIGHLIGHT_BG_FIT_CROP,
  HIGHLIGHT_BG_FIT_NINE_SLICE } from '../core/HighlightRule';
import { TagGroupRule } from '../core/TagGroupRule';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_RADIUS_TAG, HMOS_RADIUS_FULL, HMOS_FONT_TITLE_S,
  HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S,
  HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON
 ,
  HMOS_BUTTON_HEIGHT_NORMAL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { PresetPalettes } from '../theme/PresetPalettes';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 常用文字色 / 底色候选（覆盖阅读场景即可，不做完整取色器） */
const TEXT_COLORS: number[] = PresetPalettes.highlightTextColors();
const BG_COLORS: number[] = PresetPalettes.highlightBgColors();

const TARGET_LABELS: string[] = ['全部', '标题', '正文'];
const TARGET_VALUES: number[] = [HIGHLIGHT_TARGET_ALL, HIGHLIGHT_TARGET_TITLE, HIGHLIGHT_TARGET_BODY];
const UNDERLINE_LABELS: string[] = ['无', '实线', '虚线', '波浪', '双线', 'SVG', '删除线', '发光'];
const UNDERLINE_VALUES: number[] = [HIGHLIGHT_UNDERLINE_NONE, HIGHLIGHT_UNDERLINE_SOLID,
  HIGHLIGHT_UNDERLINE_DASHED, HIGHLIGHT_UNDERLINE_WAVY, HIGHLIGHT_UNDERLINE_DOUBLE,
  HIGHLIGHT_UNDERLINE_SVG, HIGHLIGHT_UNDERLINE_STRIKE, HIGHLIGHT_UNDERLINE_GLOW];
const BG_FIT_LABELS: string[] = ['平铺', '拉伸', '裁剪', '九宫格'];
const BG_FIT_VALUES: number[] = [HIGHLIGHT_BG_FIT_TILE, HIGHLIGHT_BG_FIT_STRETCH,
  HIGHLIGHT_BG_FIT_CROP, HIGHLIGHT_BG_FIT_NINE_SLICE];
const WEIGHT_LABELS: string[] = ['常规', '中等', '加粗'];
const WEIGHT_VALUES: number[] = [400, 500, 700];

/** 宽松数字输入：空/非法值回退默认，避免样式字段把整条规则存坏 */
function numberOf(text: string, fallback: number): number {
  const n: number = Number.parseFloat(text.trim());
  return Number.isFinite(n) ? n : fallback;
}

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct HighlightGroupRulePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  /** 0 = 标签分组规则，1 = 正文高亮规则 */
  @State private tab: number = 0;

  /* 标签分组规则 */
  @State private tagRules: TagGroupRule[] = [];
  @State private editingTagId: number = -1;
  @State private tagPattern: string = '';
  @State private tagGroup: string = '';
  @State private tagOrder: string = '0';
  @State private previewTags: string = '玄幻,连载中';

  /* 高亮规则 */
  @State private highlights: HighlightRule[] = [];
  @State private editingHlId: string = '';
  @State private hlName: string = '';
  @State private hlPattern: string = '';
  @State private hlSample: string = '';
  @State private hlTarget: number = HIGHLIGHT_TARGET_ALL;
  @State private hlUnderline: number = HIGHLIGHT_UNDERLINE_NONE;
  @State private hlWeight: number = 400;
  @State private hlItalic: boolean = false;
  @State private hlFontDelta: string = '0';
  @State private hlRadius: string = '4';
  @State private hlTextColor: number = 0;
  @State private hlBgColor: number = 0;
  /* 高级样式（折叠区） */
  @State private showAdvanced: boolean = false;
  @State private hlUnderlineSvg: string = '';
  @State private hlUnderlineColor: number = 0;
  @State private hlUnderlineWidth: string = '1';
  @State private hlUnderlineOffset: string = '2';
  @State private hlBgImage: string = '';
  @State private hlBgFit: number = HIGHLIGHT_BG_FIT_TILE;
  @State private hlBgScale: string = '1';
  @State private hlNpLeft: string = '0.1';
  @State private hlNpRight: string = '0.1';
  @State private hlNpTop: string = '0.1';
  @State private hlNpBottom: string = '0.1';
  @State private hlNpManual: boolean = true;
  @State private hlBgLenLeft: string = '0';
  @State private hlBgLenRight: string = '0';
  @State private hlBorderColor: number = 0;
  @State private hlBorderWidth: string = '1';
  @State private hlTextNight: number = 0;
  @State private hlBgNight: number = 0;
  @State private hlBorderNight: number = 0;
  @State private hlUnderlineNight: number = 0;

  private hlDao: HighlightRuleDao | null = null;
  private tagDao: TagGroupRuleDao | null = null;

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
    this.reload();
  }

  aboutToAppear(): void {
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.hlDao = new HighlightRuleDao(store);
      this.tagDao = new TagGroupRuleDao(store);
      return this.reload();
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  private async reload(): Promise<void> {
    if (this.tagDao !== null) {
      this.tagRules = await this.tagDao.all();
    }
    if (this.hlDao !== null) {
      this.highlights = await this.hlDao.all();
    }
  }

  /* ── 标签分组规则 ── */

  private resetTagForm(): void {
    this.editingTagId = -1;
    this.tagPattern = '';
    this.tagGroup = '';
    this.tagOrder = '0';
  }

  private async saveTagRule(): Promise<void> {
    const dao: TagGroupRuleDao | null = this.tagDao;
    if (dao === null) {
      return;
    }
    if (this.tagPattern.trim().length === 0 || this.tagGroup.trim().length === 0) {
      ToastHelper.short('匹配正则和分组名都不能为空');
      return;
    }
    const orderValue: number = parseInt(this.tagOrder, 10);
    const rule: TagGroupRule = new TagGroupRule();
    rule.id = this.editingTagId > 0 ? this.editingTagId : 0;
    rule.pattern = this.tagPattern.trim();
    rule.groupName = this.tagGroup.trim();
    rule.order = Number.isFinite(orderValue) ? orderValue : 0;
    try {
      await dao.upsert(rule);
      await this.reload();
      this.resetTagForm();
      ToastHelper.short('已保存分组规则');
    } catch (raw) {
      ToastHelper.short(`保存失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    }
  }

  private async deleteTagRule(rule: TagGroupRule): Promise<void> {
    const dao: TagGroupRuleDao | null = this.tagDao;
    if (dao === null) {
      return;
    }
    try {
      await dao.deleteById(rule.id);
      await this.reload();
      ToastHelper.short('已删除');
    } catch (raw) {
      ToastHelper.short(`删除失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    }
  }

  /** 用当前输入的标签串试一下会分到哪个组 */
  private previewGroup(): string {
    const tags: string[] = this.previewTags.split(/[,，\s]+/)
      .map((t: string): string => t.trim())
      .filter((t: string): boolean => t.length > 0);
    if (tags.length === 0) {
      return '先输入几个标签';
    }
    const specs: TagRuleSpec[] = toTagRuleSpecs(this.tagRules);
    const group: string = groupNameOfTags(tags, specs);
    return group.length > 0 ? `会归入「${group}」` : '没有规则命中';
  }

  /* ── 高亮规则 ── */

  private resetHlForm(): void {
    this.editingHlId = '';
    this.hlName = '';
    this.hlPattern = '';
    this.hlSample = '';
    this.hlTarget = HIGHLIGHT_TARGET_ALL;
    this.hlUnderline = HIGHLIGHT_UNDERLINE_NONE;
    this.hlWeight = 400;
    this.hlItalic = false;
    this.hlFontDelta = '0';
    this.hlRadius = '4';
    this.hlTextColor = 0;
    this.hlBgColor = 0;
    this.hlUnderlineSvg = '';
    this.hlUnderlineColor = 0;
    this.hlUnderlineWidth = '1';
    this.hlUnderlineOffset = '2';
    this.hlBgImage = '';
    this.hlBgFit = HIGHLIGHT_BG_FIT_TILE;
    this.hlBgScale = '1';
    this.hlNpLeft = '0.1';
    this.hlNpRight = '0.1';
    this.hlNpTop = '0.1';
    this.hlNpBottom = '0.1';
    this.hlNpManual = true;
    this.hlBgLenLeft = '0';
    this.hlBgLenRight = '0';
    this.hlBorderColor = 0;
    this.hlBorderWidth = '1';
    this.hlTextNight = 0;
    this.hlBgNight = 0;
    this.hlBorderNight = 0;
    this.hlUnderlineNight = 0;
  }

  private editHl(rule: HighlightRule): void {
    this.editingHlId = rule.id;
    this.hlName = rule.name;
    this.hlPattern = rule.pattern;
    this.hlSample = rule.sampleText;
    this.hlTarget = rule.targetScope;
    this.hlUnderline = rule.underlineMode;
    this.hlWeight = rule.fontWeight;
    this.hlItalic = rule.isItalic;
    this.hlFontDelta = `${rule.fontSizeOffset}`;
    this.hlRadius = `${Math.round(rule.borderRadius)}`;
    this.hlTextColor = rule.textColor === undefined ? 0 : rule.textColor;
    this.hlBgColor = rule.bgColor === undefined ? 0 : rule.bgColor;
    this.hlUnderlineSvg = rule.underlineSvgPath;
    this.hlUnderlineColor = rule.underlineColor === undefined ? 0 : rule.underlineColor;
    this.hlUnderlineWidth = `${rule.underlineWidth}`;
    this.hlUnderlineOffset = `${rule.underlineOffset}`;
    this.hlBgImage = rule.bgImage;
    this.hlBgFit = rule.bgImageFit;
    this.hlBgScale = `${rule.bgImageScale}`;
    this.hlNpLeft = `${rule.npLeft}`;
    this.hlNpRight = `${rule.npRight}`;
    this.hlNpTop = `${rule.npTop}`;
    this.hlNpBottom = `${rule.npBottom}`;
    this.hlNpManual = rule.manualNineSlice;
    this.hlBgLenLeft = `${rule.bgLengthOffsetLeft}`;
    this.hlBgLenRight = `${rule.bgLengthOffsetRight}`;
    this.hlBorderColor = rule.borderColor === undefined ? 0 : rule.borderColor;
    this.hlBorderWidth = `${rule.borderWidth}`;
    this.hlTextNight = rule.textColorNight === undefined ? 0 : rule.textColorNight;
    this.hlBgNight = rule.bgColorNight === undefined ? 0 : rule.bgColorNight;
    this.hlBorderNight = rule.borderColorNight === undefined ? 0 : rule.borderColorNight;
    this.hlUnderlineNight = rule.underlineColorNight === undefined ? 0 : rule.underlineColorNight;
    this.showAdvanced = true;
  }

  private async saveHlRule(): Promise<void> {
    const dao: HighlightRuleDao | null = this.hlDao;
    if (dao === null) {
      return;
    }
    if (this.hlName.trim().length === 0 || this.hlPattern.trim().length === 0) {
      ToastHelper.short('名称和匹配内容都不能为空');
      return;
    }
    // 编辑已有规则时保留本页未暴露的字段（字体路径 / 段落间距等）
    let rule: HighlightRule | null = null;
    if (this.editingHlId.length > 0) {
      rule = await dao.byId(this.editingHlId);
    }
    if (rule === null) {
      rule = new HighlightRule();
    }
    rule.name = this.hlName.trim();
    rule.pattern = this.hlPattern;
    rule.sampleText = this.hlSample;
    rule.targetScope = this.hlTarget;
    rule.underlineMode = this.hlUnderline;
    rule.fontWeight = this.hlWeight;
    rule.isItalic = this.hlItalic;
    const delta: number = parseInt(this.hlFontDelta, 10);
    rule.fontSizeOffset = Number.isFinite(delta) ? delta : 0;
    const radius: number = parseInt(this.hlRadius, 10);
    rule.borderRadius = Number.isFinite(radius) ? radius : 4;
    rule.textColor = this.hlTextColor === 0 ? undefined : this.hlTextColor;
    rule.bgColor = this.hlBgColor === 0 ? undefined : this.hlBgColor;
    rule.underlineSvgPath = this.hlUnderlineSvg.trim();
    rule.underlineColor = this.hlUnderlineColor === 0 ? undefined : this.hlUnderlineColor;
    rule.underlineWidth = numberOf(this.hlUnderlineWidth, 1);
    rule.underlineOffset = numberOf(this.hlUnderlineOffset, 2);
    rule.bgImage = this.hlBgImage.trim();
    rule.bgImageFit = this.hlBgFit;
    rule.bgImageScale = numberOf(this.hlBgScale, 1);
    rule.npLeft = numberOf(this.hlNpLeft, 0.1);
    rule.npRight = numberOf(this.hlNpRight, 0.1);
    rule.npTop = numberOf(this.hlNpTop, 0.1);
    rule.npBottom = numberOf(this.hlNpBottom, 0.1);
    rule.manualNineSlice = this.hlNpManual;
    rule.bgLengthOffsetLeft = numberOf(this.hlBgLenLeft, 0);
    rule.bgLengthOffsetRight = numberOf(this.hlBgLenRight, 0);
    rule.borderColor = this.hlBorderColor === 0 ? undefined : this.hlBorderColor;
    rule.borderWidth = numberOf(this.hlBorderWidth, 1);
    rule.textColorNight = this.hlTextNight === 0 ? undefined : this.hlTextNight;
    rule.bgColorNight = this.hlBgNight === 0 ? undefined : this.hlBgNight;
    rule.borderColorNight = this.hlBorderNight === 0 ? undefined : this.hlBorderNight;
    rule.underlineColorNight = this.hlUnderlineNight === 0 ? undefined : this.hlUnderlineNight;
    try {
      await dao.upsert(rule);
      await this.reload();
      this.resetHlForm();
      ToastHelper.short('已保存高亮规则');
    } catch (raw) {
      ToastHelper.short(`保存失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    }
  }

  private async toggleHl(rule: HighlightRule): Promise<void> {
    const dao: HighlightRuleDao | null = this.hlDao;
    if (dao === null) {
      return;
    }
    try {
      await dao.setEnabled(rule.id, !rule.enabled);
      await this.reload();
    } catch (raw) {
      ToastHelper.short(`操作失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    }
  }

  private async deleteHl(rule: HighlightRule): Promise<void> {
    const dao: HighlightRuleDao | null = this.hlDao;
    if (dao === null) {
      return;
    }
    try {
      await dao.deleteById(rule.id);
      await this.reload();
      ToastHelper.short('已删除');
    } catch (raw) {
      ToastHelper.short(`删除失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    }
  }

  /* ══════════════ UI ══════════════ */

  /**
   * 标题栏右侧内容（原自绘顶栏的右侧操作）。
   *
   * 自绘顶栏拿不到系统返回手势与标题动效，且 `.systemMaterial()` 挂在普通 Row 上
   * 不生效（`Material inactive: out of scope`）；改由 Navigation 标题栏承载。
   */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Text('分组管理')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.primary)
        .padding({ left: 10, right: 10, top: 4, bottom: 4 })
        .borderRadius(HMOS_RADIUS_TAG)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .onClick((): void => {
          router.pushUrl({ url: 'pages/BookGroupPage' });
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  @Builder
  tabBar() {
    Row() {
      this.tabItem('标签分组规则', 0)
      this.tabItem('正文高亮规则', 1)
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: 8, bottom: 8 })
  }

  @Builder
  tabItem(label: string, index: number) {
    Text(label)
      .fontSize(HMOS_FONT_BODY_S)
      .fontColor(this.tab === index ? this.colors.onPrimary : this.colors.onSurfaceVariant)
      .height(HMOS_TOUCH_TARGET_MIN)
      .layoutWeight(1)
      .textAlign(TextAlign.Center)
      .borderRadius(HMOS_RADIUS_BUTTON)
      .backgroundColor(this.tab === index ? this.colors.primary : this.colors.surfaceContainerHigh)
      .margin({ right: index === 0 ? 8 : 0 })
      .onClick((): void => {
        this.tab = index;
      })
      .hoverEffect(HoverEffect.Highlight)
  }

  @Builder
  fieldBox(label: string, value: string, placeholder: string, multiline: boolean,
    onChange: (v: string) => void) {
    Column() {
      Text(label)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 4 })
      if (multiline) {
        TextArea({ text: value, placeholder: placeholder })
          .height(72)
          .fontSize(HMOS_FONT_BODY_S)
          .onChange((v: string): void => {
            onChange(v);
          })
      } else {
        TextInput({ text: value, placeholder: placeholder })
          .height(40)
          .fontSize(HMOS_FONT_BODY_S)
          .onChange((v: string): void => {
            onChange(v);
          })
      }
    }
    .width('100%')
    .margin({ bottom: 10 })
    .alignItems(HorizontalAlign.Start)
  }

  /** chipRow 字段编号 */
  private static readonly CHIP_BG_FIT: number = 0;
  private static readonly CHIP_TARGET: number = 1;
  private static readonly CHIP_UNDERLINE: number = 2;
  private static readonly CHIP_WEIGHT: number = 3;

  /** colorRow 字段编号 */
  private static readonly COLOR_UNDERLINE: number = 0;
  private static readonly COLOR_BORDER: number = 1;
  private static readonly COLOR_TEXT_NIGHT: number = 2;
  private static readonly COLOR_BG_NIGHT: number = 3;
  private static readonly COLOR_BORDER_NIGHT: number = 4;
  private static readonly COLOR_UNDERLINE_NIGHT: number = 5;

  /** 选中态从 @State 直接读，不依赖 @Builder 形参（按值传入不刷新） */
  private chipCurrent(which: number): number {
    if (which === HighlightGroupRulePage.CHIP_BG_FIT) {
      return this.hlBgFit;
    }
    if (which === HighlightGroupRulePage.CHIP_TARGET) {
      return this.hlTarget;
    }
    if (which === HighlightGroupRulePage.CHIP_UNDERLINE) {
      return this.hlUnderline;
    }
    if (which === HighlightGroupRulePage.CHIP_WEIGHT) {
      return this.hlWeight;
    }
    return -1;
  }

  private colorCurrent(which: number): number {
    if (which === HighlightGroupRulePage.COLOR_UNDERLINE) {
      return this.hlUnderlineColor;
    }
    if (which === HighlightGroupRulePage.COLOR_BORDER) {
      return this.hlBorderColor;
    }
    if (which === HighlightGroupRulePage.COLOR_TEXT_NIGHT) {
      return this.hlTextNight;
    }
    if (which === HighlightGroupRulePage.COLOR_BG_NIGHT) {
      return this.hlBgNight;
    }
    if (which === HighlightGroupRulePage.COLOR_BORDER_NIGHT) {
      return this.hlBorderNight;
    }
    if (which === HighlightGroupRulePage.COLOR_UNDERLINE_NIGHT) {
      return this.hlUnderlineNight;
    }
    return 0;
  }

  private applyColor(which: number, c: number): void {
    if (which === HighlightGroupRulePage.COLOR_UNDERLINE) {
      this.hlUnderlineColor = c;
    } else if (which === HighlightGroupRulePage.COLOR_BORDER) {
      this.hlBorderColor = c;
    } else if (which === HighlightGroupRulePage.COLOR_TEXT_NIGHT) {
      this.hlTextNight = c;
    } else if (which === HighlightGroupRulePage.COLOR_BG_NIGHT) {
      this.hlBgNight = c;
    } else if (which === HighlightGroupRulePage.COLOR_BORDER_NIGHT) {
      this.hlBorderNight = c;
    } else if (which === HighlightGroupRulePage.COLOR_UNDERLINE_NIGHT) {
      this.hlUnderlineNight = c;
    }
  }

  @Builder
  chipRow(labels: string[], values: number[], which: number) {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(labels, (label: string, i: number) => {
        Text(label)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.chipCurrent(which) === values[i]
            ? this.colors.onPrimary : this.colors.onSurfaceVariant)
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(this.chipCurrent(which) === values[i]
            ? this.colors.primary : this.colors.surfaceContainerHigh)
          .margin({ right: 6, bottom: 6 })
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
          .onClick((): void => {
            if (which === HighlightGroupRulePage.CHIP_BG_FIT) {
              this.hlBgFit = values[i];
            } else if (which === HighlightGroupRulePage.CHIP_TARGET) {
              this.hlTarget = values[i];
            } else if (which === HighlightGroupRulePage.CHIP_UNDERLINE) {
              this.hlUnderline = values[i];
            } else if (which === HighlightGroupRulePage.CHIP_WEIGHT) {
              this.hlWeight = values[i];
            }
          })
          .hoverEffect(HoverEffect.Highlight)
      }, (label: string, i: number) => `${label}-${i}`)
    }
    .width('100%')
  }

  /** 颜色候选行：0 表示「不设置」（夜间色 undefined ≡ 跟随浅色） */
  @Builder
  colorRow(label: string, which: number) {
    Column() {
      Text(label)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 4 })
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(TEXT_COLORS, (c: number, i: number) => {
          Column()
            .width(24)
            .height(24)
            .responseRegion({ x: 0, y: -10, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .borderRadius(HMOS_RADIUS_FULL)
            .backgroundColor(c)
            .borderWidth(this.colorCurrent(which) === c ? 2 : 0)
            .borderColor(this.colors.primary)
            .margin({ right: 6, bottom: 6 })
            .onClick((): void => {
              this.applyColor(which, c);
            })
            .hoverEffect(HoverEffect.Highlight)
        }, (c: number, i: number) => `${label}-${i}`)
        Text('不设')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .onClick((): void => {
            this.applyColor(which, 0);
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
    }
    .width('100%')
    .margin({ top: 8 })
  }

  @Builder
  advancedStyles() {
    Column() {
      Row() {
        Text(this.showAdvanced ? '高级样式 ▴' : '高级样式 ▾（SVG / 背景图 / 九宫格 / 夜间色）')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.tertiary)
          .layoutWeight(1)
      }
      .width('100%')
      .onClick((): void => {
        this.showAdvanced = !this.showAdvanced;
      })
      .hoverEffect(HoverEffect.Highlight)

      if (this.showAdvanced) {
        this.fieldBox('SVG 下划线路径（下划线选 SVG 时生效）', this.hlUnderlineSvg, 'M 0 0 L 10 4', true,
          (v: string): void => {
            this.hlUnderlineSvg = v;
          })
        this.colorRow('下划线颜色', HighlightGroupRulePage.COLOR_UNDERLINE)
        this.fieldBox('下划线粗细', this.hlUnderlineWidth, '1', false, (v: string): void => {
          this.hlUnderlineWidth = v;
        })
        this.fieldBox('下划线偏移', this.hlUnderlineOffset, '2', false, (v: string): void => {
          this.hlUnderlineOffset = v;
        })

        this.fieldBox('背景图路径/URL', this.hlBgImage, '/data/.../bg.png', false, (v: string): void => {
          this.hlBgImage = v;
        })
        Text('背景图铺法')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: 6, bottom: 4 })
        this.chipRow(BG_FIT_LABELS, BG_FIT_VALUES, HighlightGroupRulePage.CHIP_BG_FIT)
        this.fieldBox('背景图缩放', this.hlBgScale, '1', false, (v: string): void => {
          this.hlBgScale = v;
        })
        Row() {
          Text('手工九宫格边距')
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(this.colors.onSurface)
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.hlNpManual })
            .selectedColor(switchSelectedColor(this.colors))
            .switchPointColor(switchPointColor(this.colors))
            .switchStyle(switchStyleFor(this.colors))
            .onChange((on: boolean): void => {
              this.hlNpManual = on;
            })
        }
        .width('100%')
        .margin({ top: 6, bottom: 6 })
        .alignItems(VerticalAlign.Center)
        Row() {
          this.fieldBox('左', this.hlNpLeft, '0.1', false, (v: string): void => {
            this.hlNpLeft = v;
          })
          this.fieldBox('右', this.hlNpRight, '0.1', false, (v: string): void => {
            this.hlNpRight = v;
          })
        }
        .width('100%')
        Row() {
          this.fieldBox('上', this.hlNpTop, '0.1', false, (v: string): void => {
            this.hlNpTop = v;
          })
          this.fieldBox('下', this.hlNpBottom, '0.1', false, (v: string): void => {
            this.hlNpBottom = v;
          })
        }
        .width('100%')
        Row() {
          this.fieldBox('中间格左偏移', this.hlBgLenLeft, '0', false, (v: string): void => {
            this.hlBgLenLeft = v;
          })
          this.fieldBox('中间格右偏移', this.hlBgLenRight, '0', false, (v: string): void => {
            this.hlBgLenRight = v;
          })
        }
        .width('100%')

        this.colorRow('边框颜色', HighlightGroupRulePage.COLOR_BORDER)
        this.fieldBox('边框粗细', this.hlBorderWidth, '1', false, (v: string): void => {
          this.hlBorderWidth = v;
        })
        this.colorRow('夜间文字色（不设=跟随浅色）', HighlightGroupRulePage.COLOR_TEXT_NIGHT)
        this.colorRow('夜间背景色', HighlightGroupRulePage.COLOR_BG_NIGHT)
        this.colorRow('夜间边框色', HighlightGroupRulePage.COLOR_BORDER_NIGHT)
        this.colorRow('夜间下划线色', HighlightGroupRulePage.COLOR_UNDERLINE_NIGHT)
      }
    }
    .width('100%')
    .margin({ top: 10 })
  }

  @Builder
  tagTab() {
    Column() {
      Column() {
        Text(this.editingTagId > 0 ? '编辑分组规则' : '新增分组规则')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.tertiary)
          .width('100%')
          .margin({ bottom: 8 })
        this.fieldBox('分类名匹配正则', this.tagPattern, '如 玄幻|仙侠', false, (v: string): void => {
          this.tagPattern = v;
        })
        this.fieldBox('归入分组', this.tagGroup, '如 玄幻小说', false, (v: string): void => {
          this.tagGroup = v;
        })
        this.fieldBox('排序（小的在前）', this.tagOrder, '0', false, (v: string): void => {
          this.tagOrder = v;
        })
        Row() {
          Button(this.editingTagId > 0 ? '保存修改' : '添加')
            .buttonStyle(ButtonStyleMode.EMPHASIZED)
            .height(HMOS_BUTTON_HEIGHT_NORMAL)
            .responseRegion({ x: 0, y: -3, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .layoutWeight(1)
            .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
            .onClick((): void => {
              this.saveTagRule();
            })
          if (this.editingTagId > 0) {
            Button('取消')
              .buttonStyle(ButtonStyleMode.TEXTUAL)
              .height(HMOS_BUTTON_HEIGHT_NORMAL)
              .responseRegion({ x: 0, y: -3, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .margin({ left: 8 })
              .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
              .onClick((): void => {
                this.resetTagForm();
              })
          }
        }
        .width('100%')
      }
      .width('100%')
      .padding(HMOS_GAP_CARD)
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(this.colors.surfaceContainerLow)
      .alignItems(HorizontalAlign.Start)

      Column() {
        Text('用标签试一下')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.tertiary)
          .width('100%')
          .margin({ bottom: 8 })
        TextInput({ text: this.previewTags, placeholder: '逗号分隔，如 玄幻,连载中' })
          .height(40)
          .fontSize(HMOS_FONT_BODY_S)
          .onChange((v: string): void => {
            this.previewTags = v;
          })
        Text(this.previewGroup())
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.colors.primary)
          .width('100%')
          .margin({ top: 8 })
      }
      .width('100%')
      .padding(HMOS_GAP_CARD)
      .margin({ top: HMOS_GAP_CARD })
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(this.colors.surfaceContainerLow)
      .alignItems(HorizontalAlign.Start)

      Column() {
        Text(`已配置 ${this.tagRules.length} 条`)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.tertiary)
          .width('100%')
          .margin({ bottom: 6 })
        if (this.tagRules.length === 0) {
          Text('还没有分组规则。加一条之后，带对应标签的书会自动归入该分组。')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .lineHeight(18)
        } else {
          ForEach(this.tagRules, (rule: TagGroupRule) => {
            Row() {
              Column() {
                Text(rule.groupName)
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.onSurface)
                  .width('100%')
                Text(`/${rule.pattern}/  排序 ${rule.order}`)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .width('100%')
                  .margin({ top: 2 })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              Text('编辑')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.primary)
                .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(this.colors.surfaceContainerHigh)
                .onClick((): void => {
                  this.editingTagId = rule.id;
                  this.tagPattern = rule.pattern;
                  this.tagGroup = rule.groupName;
                  this.tagOrder = `${rule.order}`;
                })
                .hoverEffect(HoverEffect.Highlight)
              Text('删除')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.error)
                .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(this.colors.surfaceContainerHigh)
                .margin({ left: 6 })
                .onClick((): void => {
                  this.deleteTagRule(rule);
                })
                .hoverEffect(HoverEffect.Highlight)
            }
            .width('100%')
            .padding({ top: 8, bottom: 8 })
            .alignItems(VerticalAlign.Center)
          }, (rule: TagGroupRule) => `${rule.id}-${rule.pattern}`)
        }
      }
      .width('100%')
      .padding(HMOS_GAP_CARD)
      .margin({ top: HMOS_GAP_CARD })
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(this.colors.surfaceContainerLow)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
  }

  @Builder
  hlTab() {
    Column() {
      Column() {
        Text(this.editingHlId.length > 0 ? '编辑高亮规则' : '新增高亮规则')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.tertiary)
          .width('100%')
          .margin({ bottom: 8 })
        this.fieldBox('名称', this.hlName, '如 人名高亮', false, (v: string): void => {
          this.hlName = v;
        })
        this.fieldBox('匹配内容（正则）', this.hlPattern, '如 「[^」]{2,4}」', false, (v: string): void => {
          this.hlPattern = v;
        })
        this.fieldBox('示例文本（备忘）', this.hlSample, '如 「张三」说道', true, (v: string): void => {
          this.hlSample = v;
        })

        Text('作用范围')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ bottom: 4 })
        this.chipRow(TARGET_LABELS, TARGET_VALUES, HighlightGroupRulePage.CHIP_TARGET)

        Text('下划线样式')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: 4, bottom: 4 })
        this.chipRow(UNDERLINE_LABELS, UNDERLINE_VALUES, HighlightGroupRulePage.CHIP_UNDERLINE)

        Text('字重')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: 4, bottom: 4 })
        this.chipRow(WEIGHT_LABELS, WEIGHT_VALUES, HighlightGroupRulePage.CHIP_WEIGHT)

        Row() {
          Text('斜体')
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(this.colors.onSurface)
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.hlItalic })
            .selectedColor(switchSelectedColor(this.colors))
            .switchPointColor(switchPointColor(this.colors))
            .switchStyle(switchStyleFor(this.colors))
            .onChange((on: boolean): void => {
              this.hlItalic = on;
            })
        }
        .width('100%')
        .margin({ top: 6, bottom: 6 })
        .alignItems(VerticalAlign.Center)

        this.fieldBox('字号偏移（相对正文，可负）', this.hlFontDelta, '0', false, (v: string): void => {
          this.hlFontDelta = v;
        })
        this.fieldBox('圆角', this.hlRadius, '4', false, (v: string): void => {
          this.hlRadius = v;
        })

        Text('文字颜色')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ bottom: 4 })
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(TEXT_COLORS, (c: number, i: number) => {
            Column()
              .width(28)
              .height(28)
              .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .borderRadius(HMOS_RADIUS_CARD)
              .backgroundColor(c)
              .borderWidth(this.hlTextColor === c ? 2 : 0)
              .borderColor(this.colors.primary)
              .margin({ right: 8, bottom: 6 })
              .onClick((): void => {
                this.hlTextColor = c;
              })
              .hoverEffect(HoverEffect.Highlight)
          }, (c: number, i: number) => `tc-${i}-${c}`)
          Text('不设')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(this.colors.surfaceContainerHigh)
            .onClick((): void => {
              this.hlTextColor = 0;
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')

        Text('背景颜色')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: 8, bottom: 4 })
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(BG_COLORS, (c: number, i: number) => {
            Column()
              .width(28)
              .height(28)
              .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .borderRadius(HMOS_RADIUS_CARD)
              .backgroundColor(c)
              .borderWidth(this.hlBgColor === c ? 2 : 0)
              .borderColor(this.colors.primary)
              .margin({ right: 8, bottom: 6 })
              .onClick((): void => {
                this.hlBgColor = c;
              })
              .hoverEffect(HoverEffect.Highlight)
          }, (c: number, i: number) => `bc-${i}-${c}`)
          Text('不设')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(this.colors.surfaceContainerHigh)
            .onClick((): void => {
              this.hlBgColor = 0;
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')

        this.advancedStyles()

        Row() {
          Button(this.editingHlId.length > 0 ? '保存修改' : '添加')
            .buttonStyle(ButtonStyleMode.EMPHASIZED)
            .height(HMOS_BUTTON_HEIGHT_NORMAL)
            .responseRegion({ x: 0, y: -3, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .layoutWeight(1)
            .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
            .onClick((): void => {
              this.saveHlRule();
            })
          if (this.editingHlId.length > 0) {
            Button('取消')
              .buttonStyle(ButtonStyleMode.TEXTUAL)
              .height(HMOS_BUTTON_HEIGHT_NORMAL)
              .responseRegion({ x: 0, y: -3, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .margin({ left: 8 })
              .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
              .onClick((): void => {
                this.resetHlForm();
              })
          }
        }
        .width('100%')
        .margin({ top: 10 })
      }
      .width('100%')
      .padding(HMOS_GAP_CARD)
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(this.colors.surfaceContainerLow)
      .alignItems(HorizontalAlign.Start)

      Column() {
        Text(`已配置 ${this.highlights.length} 条`)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.tertiary)
          .width('100%')
          .margin({ bottom: 6 })
        if (this.highlights.length === 0) {
          Text('还没有高亮规则。加一条之后，正文里匹配到的内容会按这里设定的样式显示。')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .lineHeight(18)
        } else {
          ForEach(this.highlights, (rule: HighlightRule) => {
            Row() {
              Column() {
                Text(rule.name)
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.onSurface)
                  .width('100%')
                Text(`/${rule.pattern}/`)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .width('100%')
                  .margin({ top: 2 })
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              Toggle({ type: ToggleType.Switch, isOn: rule.enabled })
                .selectedColor(switchSelectedColor(this.colors))
                .switchPointColor(switchPointColor(this.colors))
                .switchStyle(switchStyleFor(this.colors))
                .onChange((): void => {
                  this.toggleHl(rule);
                })
              Text('编辑')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.primary)
                .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(this.colors.surfaceContainerHigh)
                .margin({ left: 8 })
                .onClick((): void => {
                  this.editHl(rule);
                })
                .hoverEffect(HoverEffect.Highlight)
              Text('删除')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.error)
                .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(this.colors.surfaceContainerHigh)
                .margin({ left: 6 })
                .onClick((): void => {
                  this.deleteHl(rule);
                })
                .hoverEffect(HoverEffect.Highlight)
            }
            .width('100%')
            .padding({ top: 8, bottom: 8 })
            .alignItems(VerticalAlign.Center)
          }, (rule: HighlightRule) => `${rule.id}-${rule.name}`)
        }
      }
      .width('100%')
      .padding(HMOS_GAP_CARD)
      .margin({ top: HMOS_GAP_CARD })
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(this.colors.surfaceContainerLow)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Navigation() {
      Column() {
        this.tabBar()
        Scroll() {
          Column() {
            if (this.tab === 0) {
              this.tagTab()
            } else {
              this.hlTab()
            }
            Blank().height(HMOS_GAP_SECTION)
          }
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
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
    .title('高亮与自动分组', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
