/**
 * TXT 目录规则预览（我的 → TXT 目录规则 → 预览 / 上游 MainRouteTxtTocRulePreview）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/book/txtTocRule/TxtTocRulePreviewActivity.kt
 *
 * 用途：贴一段 TXT 开头文字 → 立刻看到「这套规则会把哪些行当成章节标题」，
 * 用来调规则，而不是反复导入整本书看效果。
 *
 * 链路（全部复用既有模块，无新增解析逻辑）：
 *   book/TxtParser.compilePattern(rule.chapterRule) → RegExp
 *   逐行匹配 → 章节标题列表（与真实解析同一套正则编译口径）
 *   book/TxtParser.selectRule(sample, options) → 自动推荐最合适的规则
 *   规则来源：data/dao/SmallRuleDaos.TxtTocRuleDao（用户规则）+ TxtParser.builtinRules()
 *
 * 为什么不用 parseText 做预览：parseText 面向整文件（含分块扫描、字符集探测、字数统计），
 * 对「贴一段样例」来说太重，而且会把警告噪声混进预览结果。这里只做正则匹配，
 * 与真实解析共用 compilePattern，所以口径一致。
 */
import { HIconButton, TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { TxtTocRuleDao } from '../data/dao/SmallRuleDaos';
// 注意：core/TxtTocRule 是 class（带 id，DAO 用），book/TxtParser 内部的 TxtTocRule 是 interface（解析器用）。
// ArkTS 不支持结构性类型兼容，两者必须显式转换，否则编译报 arkts-no-structural-typing。
import { TxtTocRule as DbTocRule } from '../core/TxtTocRule';
import {
  TxtParser, TxtParseOptions, TxtRuleSelection, TxtTocRule as ParserTocRule
} from '../book/TxtParser';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_FONT_DISPLAY_S,
  HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON, HMOS_RADIUS_FULL, HMOS_RADIUS_TAG
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';
import { AppButton, APP_BTN_LG, APP_BTN_SM, APP_BTN_TEXT, APP_BTN_TEXT_SUBTLE } from '../ui/AppButton';
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** DB 实体（class）→ 解析器规则（interface） */
function toParserRule(d: DbTocRule): ParserTocRule {
  const out: ParserTocRule = {
    name: d.name,
    chapterRule: d.chapterRule,
    volumeRule: d.volumeRule,
    example: d.example,
    serialNumber: d.serialNumber,
    enable: d.enable
  };
  return out;
}
/** 预览最多展示的匹配行数 */
const MAX_PREVIEW_ROWS: number = 60;
/** 默认样例（贴进去就能看到效果） */
const SAMPLE_TEXT: string = `第一章 初入江湖
　　天色将明，山道上薄雾未散。
　　少年背着长剑，一步一步往上走。

第二章 剑鸣
　　剑出鞘的声音很轻，像风穿过竹林。

第三章 夜雨
　　那一夜雨下得很大。

卷三 风起
第四章 旧识
　　他在酒楼里认出了那个人。`;

class RuleRow {
  rule: ParserTocRule | null = null;
  /** 来源：用户 / 内置 */
  source: string = '';

  constructor(rule: ParserTocRule, source: string) {
    this.rule = rule;
    this.source = source;
  }

  /** 展示名 */
  label(): string {
    const r: ParserTocRule | null = this.rule;
    if (r === null) {
      return '(无效规则)';
    }
    const name: string = r.name.length > 0 ? r.name : '(未命名规则)';
    return `${name}${r.enable ? '' : '（已停用）'}`;
  }
}

@Entry
@Component
struct TxtTocRulePreviewPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private sample: string = SAMPLE_TEXT;
  @State private rules: RuleRow[] = [];
  /** 当前选中的规则下标（-1 = 未选） */
  @State private selectedIndex: number = -1;
  /** 预览出的章节标题 */
  @State private matchedTitles: string[] = [];
  /** 卷标题（volumeRule 命中） */
  @State private matchedVolumes: string[] = [];
  /** 匹配总行数（可能大于展示数） */
  @State private matchCount: number = 0;
  @State private previewError: string = '';
  /** 自动推荐结果说明 */
  @State private recommendedText: string = '';
  @State private isLoading: boolean = false;

  private dao: TxtTocRuleDao | null = null;
  /** 用于 selectRule 的 options（复用默认值） */
  private options: TxtParseOptions = TxtParser.defaultOptions();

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
    this.loadRules();
  }

  aboutToAppear(): void {
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.dao = new TxtTocRuleDao(store);
      return this.loadRules();
    }).catch((e: Error) => {
      ToastHelper.short(`加载规则失败：${e.message}`);
    });
  }

  private async loadRules(): Promise<void> {
    this.isLoading = true;
    try {
      const rows: RuleRow[] = [];
      if (this.dao !== null) {
        const userRules: DbTocRule[] = await this.dao.all();
        for (let i = 0; i < userRules.length; i++) {
          rows.push(new RuleRow(toParserRule(userRules[i]), '用户'));
        }
      }
      const builtins: ParserTocRule[] = TxtParser.builtinRules();
      for (let i = 0; i < builtins.length; i++) {
        rows.push(new RuleRow(builtins[i], '内置'));
      }
      this.rules = rows;
      // 默认选中第一条启用规则并立即预览
      for (let i = 0; i < rows.length; i++) {
        const r: ParserTocRule | null = rows[i].rule;
        if (r !== null && r.enable) {
          this.selectedIndex = i;
          this.runPreview(r);
          break;
        }
      }
    } catch (raw) {
      ToastHelper.short(`加载失败：${raw instanceof Error ? raw.message : String(raw)}`);
    } finally {
      this.isLoading = false;
    }
  }

  /** 用一条规则做即时预览（与真实解析共用 compilePattern） */
  private runPreview(rule: ParserTocRule): void {
    this.previewError = '';
    this.matchedTitles = [];
    this.matchedVolumes = [];
    this.matchCount = 0;

    if (this.sample.trim().length === 0) {
      this.previewError = '请先贴一段样例文字';
      return;
    }
    const chapterPattern: RegExp | null = TxtParser.compilePattern(rule.chapterRule);
    if (chapterPattern === null) {
      this.previewError = `章节规则无法编译为正则：${rule.chapterRule}`;
      return;
    }
    const volumePattern: RegExp | null = rule.volumeRule.length > 0
      ? TxtParser.compilePattern(rule.volumeRule)
      : null;

    const lines: string[] = this.sample.split('\n');
    const titles: string[] = [];
    const volumes: string[] = [];
    let count: number = 0;
    for (let i = 0; i < lines.length; i++) {
      const line: string = lines[i].trim();
      if (line.length === 0) {
        continue;
      }
      // 卷规则优先（与 TxtParser 内部顺序一致：先判卷，再判章）
      if (volumePattern !== null && volumePattern.test(line)) {
        count++;
        if (volumes.length < MAX_PREVIEW_ROWS) {
          volumes.push(line);
        }
        continue;
      }
      if (chapterPattern.test(line)) {
        count++;
        if (titles.length < MAX_PREVIEW_ROWS) {
          titles.push(line);
        }
      }
    }
    this.matchedTitles = titles;
    this.matchedVolumes = volumes;
    this.matchCount = count;
    if (count === 0) {
      this.previewError = '这段样例里没有任何行命中该规则 —— 换一条规则或调整正则';
    }
  }

  /** 自动推荐：用 TxtParser.selectRule 找出最合适的规则 */
  private autoDetect(): void {
    if (this.sample.trim().length === 0) {
      ToastHelper.short('请先贴一段样例文字');
      return;
    }
    try {
      const userRules: ParserTocRule[] = [];
      for (let i = 0; i < this.rules.length; i++) {
        const r: ParserTocRule | null = this.rules[i].rule;
        if (this.rules[i].source === '用户' && r !== null) {
          userRules.push(r);
        }
      }
      this.options.userRules = userRules;
      const selection: TxtRuleSelection = TxtParser.selectRule(this.sample, this.options);
      const picked: ParserTocRule | null = selection.rule;
      if (picked === null) {
        ToastHelper.short('没有找到合适的规则');
        return;
      }
      // 找到选中的规则在列表里的位置
      for (let i = 0; i < this.rules.length; i++) {
        const r: ParserTocRule | null = this.rules[i].rule;
        if (r !== null && r.chapterRule === picked.chapterRule) {
          this.selectedIndex = i;
          break;
        }
      }
      this.recommendedText = `推荐：${picked.name.length > 0 ? picked.name : '(未命名)'}`
        + `（${selection.source === 'user' ? '用户规则' : '内置规则'}）`;
      this.runPreview(picked);
      ToastHelper.short('已按样例推荐规则');
    } catch (raw) {
      ToastHelper.short(`推荐失败：${raw instanceof Error ? raw.message : String(raw)}`);
    }
  }

  private selectedRule(): ParserTocRule | null {
    if (this.selectedIndex < 0 || this.selectedIndex >= this.rules.length) {
      return null;
    }
    return this.rules[this.selectedIndex].rule;
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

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
    Navigation() {
      Column() {

        Scroll() {
          Column() {
            this.sampleCard()
            this.ruleCard()
            this.resultCard()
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
    .title('目录规则预览', {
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
    Row({ space: 4 }) {
      HIconButton({
        name: 'wand_and_stars',
        iconColor: this.colors.onSurface,
        description: '自动识别',
        onTap: (): void => {
          this.autoDetect();
        }
      })
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  /* ─────────── 样例 ─────────── */

  @Builder
  sampleCard() {
    Column() {
      Row() {
        Text('样例文字')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .layoutWeight(1)
        AppButton({
          label: '清空',
          colors: this.colors,
          variant: APP_BTN_TEXT_SUBTLE,
          sizeTier: APP_BTN_SM,
          onTap: (): void => {
            this.sample = '';
            this.matchedTitles = [];
            this.matchedVolumes = [];
            this.matchCount = 0;
          }
        })
      }
      .width('100%')
      .margin({ bottom: 6 })

      TextArea({ text: this.sample, placeholder: '把 TXT 开头几百字贴进来' })
        .height(160)
        .fontSize(HMOS_FONT_BODY_S)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceContainer)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .width('100%')
        .onChange((v: string): void => {
          this.sample = v;
          const rule: ParserTocRule | null = this.selectedRule();
          if (rule !== null) {
            this.runPreview(rule);
          }
        })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 规则选择 ─────────── */

  @Builder
  ruleCard() {
    Column() {
      Row() {
        Text(`规则（${this.rules.length}）`)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .layoutWeight(1)
        if (this.isLoading) {
          Text('加载中…')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
      }
      .width('100%')
      .margin({ bottom: 6 })

      if (this.rules.length === 0) {
        Text('还没有可用的规则\n可以在「我的 → TXT 目录规则」里新建')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
      } else {
        ForEach(this.rules, (r: RuleRow, idx: number) => {
          Row() {
            Column() {
              Row() {
                Text(r.label())
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(idx === this.selectedIndex ? this.colors.primary : this.colors.onSurface)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                Text(r.source)
                  .fontSize(HMOS_FONT_CAPTION_L)
                  .fontColor(r.source === '用户' ? this.colors.secondary : this.colors.onSurfaceVariant)
                  .height(18)
                  .padding({ left: 4, right: 4 })
                  .borderRadius(HMOS_RADIUS_TAG)
                  .backgroundColor(r.source === '用户'
                    ? Md3ColorScheme.withAlpha(this.colors.secondary, 0.12)
                    : this.colors.surfaceContainerHigh)
              }
              .width('100%')
              Text(r.rule !== null ? r.rule.chapterRule : '')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
                .margin({ top: 2 })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            if (idx === this.selectedIndex) {
              Stack() {
                  HIcon({ name: 'check', iconSize: 20,
                    color: this.colors.primary })
                }
                .animation({ duration: 150, curve: Curve.FastOutSlowIn })
                .margin({ left: 8 })
            }
          }
          .width('100%')
          .padding({ top: 8, bottom: 8 })
          .alignItems(VerticalAlign.Center)
          .accessibilityDescription('确认')
          .onClick((): void => {
            const picked: ParserTocRule | null = r.rule;
            if (picked === null) {
              return;
            }
            this.selectedIndex = idx;
            this.recommendedText = '';
            this.runPreview(picked);
          })
          .hoverEffect(HoverEffect.Highlight)
          if (idx < this.rules.length - 1) {
            Divider().color(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08))
          }
        }, (r: RuleRow, idx: number) => `${idx}|${r.rule !== null ? r.rule.chapterRule : ''}`)
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 预览结果 ─────────── */

  @Builder
  resultCard() {
    Column() {
      Row() {
        Text('预览结果')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .layoutWeight(1)
        Text(`命中 ${this.matchCount} 行`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.matchCount > 0 ? this.colors.primary : this.colors.onSurfaceVariant)
      }
      .width('100%')
      .margin({ bottom: 6 })

      if (this.recommendedText.length > 0) {
        Text(this.recommendedText)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.tertiary)
          .width('100%')
          .padding(6)
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.tertiary, 0.10))
          .margin({ bottom: 8 })
      }

      if (this.previewError.length > 0) {
        Text(this.previewError)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.error)
          .width('100%')
      } else {
        Row() {
          Column() {
            Text(`${this.matchedVolumes.length + this.matchedTitles.length}`)
              .fontSize(HMOS_FONT_DISPLAY_S)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.colors.primary)
            Text('识别到的标题')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          if (this.matchedVolumes.length > 0) {
            Column() {
              Text(`${this.matchedVolumes.length}`)
                .fontSize(HMOS_FONT_DISPLAY_S)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.colors.secondary)
              Text('其中卷标题')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
            }
            .alignItems(HorizontalAlign.Start)
          }
        }
        .width('100%')
        .margin({ bottom: 8 })

        ForEach(this.matchedVolumes, (t: string) => {
          Text(`\u25B8 ${t}`)
            .fontSize(HMOS_FONT_BODY_M)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.colors.secondary)
            .width('100%')
            .margin({ bottom: 4 })
        }, (t: string, i: number) => `v${i}|${t}`)

        ForEach(this.matchedTitles, (t: string) => {
          Text(`  ${t}`)
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .width('100%')
            .margin({ bottom: 4 })
        }, (t: string, i: number) => `c${i}|${t}`)

        if (this.matchCount > this.matchedTitles.length + this.matchedVolumes.length) {
          Text(`…还有 ${this.matchCount - this.matchedTitles.length - this.matchedVolumes.length} 行未展示`)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .margin({ top: 4 })
        }
      }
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
        .margin({ bottom: 4 })
      Text('· 预览与真实解析共用同一个正则编译入口，口径一致\n'
        + '· 卷规则优先于章规则，与解析器内部顺序相同\n'
        + '· 「自动识别」按样例里的标题密度挑最合适的规则（用户规则优先）\n'
        + '· 预览只做正则匹配，不判断章节正文长度与重复标题')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .lineHeight(17)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }
}
