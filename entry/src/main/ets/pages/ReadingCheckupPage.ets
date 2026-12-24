/**
 * 阅读体检页：
 *   · 30 秒版式体检：同一段文字给出紧凑/标准/宽松三套真实版式，选最不累的一套
 *   · 阅读处方：展示预计每行字数、对比度，可一键应用 / 撤销 / 复制粘贴处方码
 *   · 设置体检清单：逐项给出通过或建议，并支持一键采用建议
 * 所有计算在 core/ReadingCheckup.ets（纯逻辑，有 Node 断言）。
 */
import { router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import {
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_S,
  HMOS_GAP_CARD, HMOS_RADIUS_CARD, HMOS_RADIUS_TAG, HMOS_TOUCH_TARGET_MIN,
  HMOS_MARGIN_SIDE,
} from '../theme/HmosTokens';
import { PrefsSettingsStore } from '../utils/PrefsSettingsStore';
import { AppSettings, SettingsViewModel } from '../viewmodel/SettingsViewModel';
import { ToastHelper } from '../ui/ToastHelper';
import { HIcon } from '../ui/HarmonyIcon';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  ReadingPrescription, CheckupReport, CheckupIssue, CheckupPalette, CheckupSettings,
  evaluateCheckup, buildPrescriptionFromChoice, encodePrescription, decodePrescription,
  estimateCharsPerLine
} from '../core/ReadingCheckup';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const READER_SETTINGS_CHANGED_KEY: string = 'readerSettingsChangedAt';
const PAGE_PADDING: number = 16;
const SAMPLE_TEXT: string = '夜色像一块浸了水的布，慢慢落下。远处的灯火一盏盏亮起来，风从窗缝里钻进来，带着一点旧纸和雨水的气味。';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct ReadingCheckupPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  @State private vm: SettingsViewModel = new SettingsViewModel(new PrefsSettingsStore());
  @State private report: CheckupReport = new CheckupReport();
  @State private preset: string = 'standard';
  @State private prescription: ReadingPrescription = new ReadingPrescription();
  @State private codeInput: string = '';
  @State private canUndo: boolean = false;
  private undoSnapshot: AppSettings | null = null;

  aboutToAppear(): void {
    this.vm.load();
    this.undoSnapshot = null;
    this.canUndo = false;
    this.refresh(false);
  }

  private palette(): CheckupPalette {
    const p = this.vm.previewPalette();
    return new CheckupPalette(p.background, p.text, p.isDark);
  }

  private checkupSettings(): CheckupSettings {
    return new CheckupSettings(this.vm.fontSize, this.vm.lineSpacing, this.vm.paragraphSpacing,
      this.vm.letterSpacing, this.vm.pagePadding, this.vm.backgroundImageUri);
  }

  private refresh(rebuildPrescription: boolean): void {
    this.report = evaluateCheckup(this.checkupSettings(), this.winWidth, this.palette(),
      this.vm.backgroundImageUri.length > 0);
    if (rebuildPrescription) {
      this.prescription = buildPrescriptionFromChoice(this.checkupSettings(), this.preset);
    }
  }

  private choosePreset(name: string): void {
    this.preset = name;
    this.prescription = buildPrescriptionFromChoice(this.checkupSettings(), name);
  }

  private rememberUndo(): void {
    if (this.undoSnapshot === null) {
      this.undoSnapshot = this.vm.snapshot();
      this.canUndo = true;
    }
  }

  private markChanged(): void {
    AppStorage.setOrCreate<number>(READER_SETTINGS_CHANGED_KEY, Date.now());
  }

  private applyPrescription(p: ReadingPrescription): void {
    this.rememberUndo();
    this.vm.setFontSize(p.fontSize);
    this.vm.setLineSpacing(p.lineSpacing);
    this.vm.setParagraphSpacing(p.paragraphSpacing);
    this.vm.setLetterSpacing(p.letterSpacing);
    this.vm.setPagePadding(p.pagePadding);
    this.vm.save();
    this.markChanged();
    this.refresh(false);
    ToastHelper.short('已应用阅读处方，返回阅读页生效');
  }

  private applyIssueFix(issue: CheckupIssue): void {
    if (issue.fixField.length === 0) {
      return;
    }
    this.rememberUndo();
    if (issue.fixField === 'fontSize') {
      this.vm.setFontSize(issue.fixValue);
    } else if (issue.fixField === 'lineSpacing') {
      this.vm.setLineSpacing(issue.fixValue);
    } else if (issue.fixField === 'paragraphSpacing') {
      this.vm.setParagraphSpacing(issue.fixValue);
    } else if (issue.fixField === 'letterSpacing') {
      this.vm.setLetterSpacing(issue.fixValue);
    } else if (issue.fixField === 'pagePadding') {
      this.vm.setPagePadding(issue.fixValue);
    }
    this.vm.save();
    this.markChanged();
    this.refresh(true);
    ToastHelper.short('已采用建议');
  }

  private undo(): void {
    const snap: AppSettings | null = this.undoSnapshot;
    if (snap === null) {
      return;
    }
    this.vm.setFontSize(snap.fontSize);
    this.vm.setLineSpacing(snap.lineSpacing);
    this.vm.setParagraphSpacing(snap.paragraphSpacing);
    this.vm.setLetterSpacing(snap.letterSpacing);
    this.vm.setPagePadding(snap.pagePadding);
    this.vm.save();
    this.markChanged();
    this.undoSnapshot = null;
    this.canUndo = false;
    this.refresh(true);
    ToastHelper.short('已恢复体检前的设置');
  }

  private copyPrescriptionCode(): void {
    const code: string = encodePrescription(this.prescription);
    this.codeInput = code;
    try {
      const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, code);
      pasteboard.getSystemPasteboard().setData(data).then((): void => {
        ToastHelper.short('处方码已复制');
      }).catch((): void => {
        ToastHelper.short('复制失败，可长按处方码手动复制');
      });
    } catch (e) {
      ToastHelper.short('复制失败，可长按处方码手动复制');
    }
  }

  private importPrescriptionCode(): void {
    const text: string = this.codeInput.trim();
    if (text.length === 0) {
      ToastHelper.short('先粘贴 LD1- 开头的处方码');
      return;
    }
    const p: ReadingPrescription | null = decodePrescription(text);
    if (p === null) {
      ToastHelper.short('处方码无效（需 LD1- 开头且内容完整）');
      return;
    }
    this.preset = p.preset;
    this.prescription = p;
    this.applyPrescription(p);
  }

  private presetLabel(): string {
    if (this.preset === 'compact') {
      return '紧凑';
    }
    if (this.preset === 'loose') {
      return '宽松';
    }
    return '标准';
  }

  private previewOf(name: string): ReadingPrescription {
    if (this.preset === name) {
      return this.prescription;
    }
    return buildPrescriptionFromChoice(this.checkupSettings(), name);
  }

  /** 所选处方（不是已应用设置）的每行字数估算，供摘要显示 */
  private prescriptionChars(p: ReadingPrescription): number {
    const s = new CheckupSettings(p.fontSize, p.lineSpacing, p.paragraphSpacing,
      p.letterSpacing, p.pagePadding, '');
    return estimateCharsPerLine(s, this.winWidth);
  }

  private paragraphText(p: ReadingPrescription): string {
    return p.paragraphSpacing < 0 ? '跟随行高' : `${p.paragraphSpacing} vp`;
  }

  private colorForIssue(issue: CheckupIssue): number {
    if (issue.passed) {
      return this.colors.tertiary;
    }
    return issue.severity === 'warn' ? this.colors.error : this.colors.secondary;
  }

  private statusText(issue: CheckupIssue): string {
    if (issue.passed) {
      return issue.severity === 'info' ? '提示' : '通过';
    }
    return '建议调整';
  }

  @Builder
  navTitle() {
    Column() {
      Text('阅读体检')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onSurface)
      Text('30 秒找到最不累的版式')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
    }
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  sectionTitle(text: string, desc: string) {
    Column() {
      Text(text)
        .fontSize(HMOS_FONT_BODY_M)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onSurface)
      if (desc.length > 0) {
        Text(desc)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 2 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: 12, bottom: 6 })
  }

  @Builder
  presetCard(name: string, title: string, hint: string) {
    Column() {
      Row() {
        Text(title)
          .fontSize(HMOS_FONT_BODY_S)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        Text(this.preset === name ? '已选中' : hint)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.preset === name ? this.colors.primary : this.colors.onSurfaceVariant)
      }
      .width('100%')
      .margin({ bottom: 6 })
      Text(SAMPLE_TEXT)
        .width('100%')
        .fontSize(this.previewOf(name).fontSize)
        .lineHeight(this.previewOf(name).fontSize * this.previewOf(name).lineSpacing)
        .letterSpacing(this.previewOf(name).letterSpacing)
        .fontColor(this.vm.resolvedTextColor())
        .maxLines(4)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .padding(12)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.vm.resolvedBackgroundColor())
    .border({
      width: this.preset === name ? 2 : 1,
      color: this.preset === name ? this.colors.primary : this.colors.outlineVariant
    })
    .margin({ bottom: 8 })
    .onClick((): void => {
      this.choosePreset(name);
    })
  }

  @Builder
  choiceCard() {
    Column() {
      this.sectionTitle('30 秒版式体检', '读下面三段相同的文字，点选读起来最不累的一段')
      this.presetCard('compact', '紧凑', '字号小一点 · 行距紧一点')
      this.presetCard('standard', '标准', '跟随当前设置')
      this.presetCard('loose', '宽松', '字号大一点 · 行距宽一点')

      Column() {
        Text(`当前选择：${this.presetLabel()}`)
          .fontSize(HMOS_FONT_BODY_S)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
        Text(`字号 ${this.prescription.fontSize}fp · 行距 ${this.prescription.lineSpacing} 倍 · 段距 ${this.paragraphText(this.prescription)} · 边距 ${this.prescription.pagePadding}vp · 每行约 ${this.prescriptionChars(this.prescription)} 字`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 4 })
        Row({ space: 8 }) {
          Button('应用当前处方')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onPrimary)
            .height(34)
            .backgroundColor(this.colors.primary)
            .onClick((): void => { this.applyPrescription(this.prescription); })
          Button('复制处方码')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.primary)
            .height(34)
            .backgroundColor(this.colors.surfaceContainerHigh)
            .onClick((): void => { this.copyPrescriptionCode(); })
          if (this.canUndo) {
            Button('撤销')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .height(34)
              .backgroundColor(this.colors.surfaceContainerHigh)
              .onClick((): void => { this.undo(); })
          }
        }
        .width('100%')
        .margin({ top: 8 })
      }
      .width('100%')
      .padding(12)
      .backgroundColor(this.colors.surfaceContainerLow)
      .borderRadius(HMOS_RADIUS_CARD)
      .alignItems(HorizontalAlign.Start)

      Row({ space: 8 }) {
        TextInput({ text: this.codeInput, placeholder: '粘贴 LD1- 处方码' })
          .layoutWeight(1)
          .height(HMOS_TOUCH_TARGET_MIN)
          .fontSize(HMOS_FONT_CAPTION_M)
          .onChange((v: string): void => { this.codeInput = v; })
        Button('导入')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onPrimary)
          .height(HMOS_TOUCH_TARGET_MIN)
          .backgroundColor(this.colors.secondary)
          .onClick((): void => { this.importPrescriptionCode(); })
      }
      .width('100%')
      .margin({ top: 8 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .borderRadius(HMOS_RADIUS_CARD)
    .margin({ bottom: 12 })
  }

  @Builder
  checkupCard() {
    Column() {
      this.sectionTitle('当前设置体检', `按屏幕宽度 ${this.winWidth}vp 与当前主题对比度检查`)
      ForEach(this.report.items, (item: CheckupIssue) => {
        Column() {
          Row() {
            Text(this.statusText(item))
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colorForIssue(item))
              .width(56)
            Text(item.title)
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(this.colors.onSurface)
              .layoutWeight(1)
            Text(item.value)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          if (item.detail.length > 0) {
            Text(item.detail)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .margin({ top: 3, left: 56 })
              .width('100%')
          }
          if (!item.passed && item.suggestion.length > 0) {
            Row() {
              Text(item.suggestion)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .layoutWeight(1)
              if (item.fixField.length > 0) {
                Button('采用建议')
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.primary)
                  .height(28)
                  .backgroundColor(this.colors.surfaceContainerHigh)
                  .margin({ left: 8 })
                  .onClick((): void => { this.applyIssueFix(item); })
              }
            }
            .width('100%')
            .margin({ top: 4, left: 56 })
            .alignItems(VerticalAlign.Center)
          }
        }
        .width('100%')
        .padding({ top: 8, bottom: 8 })
        .border({ width: { bottom: 1 }, color: this.colors.outlineVariant })
      }, (item: CheckupIssue) => `${item.id}|${item.passed}|${item.value}|${item.detail}|${item.suggestion}`)
      Text(`通过 ${this.report.passedCount} 项，建议调整 ${this.report.warnCount} 项。体检结果只保存在本机，不联网。`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 10 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .borderRadius(HMOS_RADIUS_CARD)
    .margin({ bottom: 12 })
  }

  @Builder
  dataCard() {
    Row() {
      Column() {
        Text('阅读习惯体检')
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.colors.onSurface)
        Text('查看最近 30 天阅读画像、深夜阅读与休息提醒')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Row({ space: 2 }) {
        Text('查看')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.primary)
        HIcon({ name: 'chevron_right', iconSize: 16, color: this.colors.primary })
      }
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .borderRadius(HMOS_RADIUS_CARD)
    .alignItems(VerticalAlign.Center)
    .margin({ bottom: 24 })
    .onClick((): void => {
      router.pushUrl({ url: 'pages/ReadRecordOverviewPage' }).catch((): void => {});
    })
  }

  build() {
    Navigation() {
      Column() {
        Scroll() {
          Column() {
            this.choiceCard()
            this.checkupCard()
            this.dataCard()
          }
          .width('100%')
          .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: 4 })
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
    .title(this.navTitle, {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
