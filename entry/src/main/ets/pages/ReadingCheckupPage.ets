/**
 * 阅读体检页：
 *   · 30 秒版式体检：同一段文字给出紧凑/标准/宽松三套真实版式，选最不累的一套
 *   · 阅读处方：展示预计每行字数、对比度，可一键应用 / 撤销 / 复制粘贴处方码（LD2-，兼容 LD1-）
 *   · 设置体检清单：逐项给出通过/建议/提示，支持单项采用建议与「全部采用建议」
 * 所有计算在 core/ReadingCheckup.ets（纯逻辑，有 Node 断言）。
 */
import { router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import {
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_S,
  HMOS_GAP_CARD, HMOS_RADIUS_CARD, HMOS_RADIUS_TAG, HMOS_TOUCH_TARGET_MIN,
  HMOS_MARGIN_SIDE,
} from '../theme/HmosTokens';
import { PrefsSettingsStore } from '../utils/PrefsSettingsStore';
import { AppSettings, SettingsViewModel } from '../viewmodel/SettingsViewModel';
import { AppPrefs, PREF_EYE_ON, PREF_EYE_AUTO_NIGHT, PREF_EYE_SCHEDULE } from '../utils/AppPrefs';
import {
  SettingsBridge, KEY_READER_ONE_HAND, KEY_REST_REMINDER_ENABLED, KEY_REST_REMINDER_MINUTES
} from '../utils/SettingsBridge';
import { ToastHelper } from '../ui/ToastHelper';
import { HIcon } from '../ui/HarmonyIcon';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  ReadingPrescription, CheckupReport, CheckupIssue, CheckupPalette, CheckupSettings,
  evaluateCheckup, buildPrescriptionFromChoice, encodePrescription, decodePrescription,
  estimateCharsPerLine, readerMaxWidthFor,
  CHECKUP_REST_MINUTES_MIN, CHECKUP_REST_MINUTES_MAX, CHECKUP_REST_MINUTES_SUGGEST,
  CHECKUP_AUTO_TURN_ON_KEY, CHECKUP_AUTO_TURN_SECONDS_KEY
} from '../core/ReadingCheckup';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const READER_SETTINGS_CHANGED_KEY: string = 'readerSettingsChangedAt';
const PAGE_PADDING: number = 16;
const SAMPLE_TEXT: string = '夜色像一块浸了水的布，慢慢落下。远处的灯火一盏盏亮起来，风从窗缝里钻进来，带着一点旧纸和雨水的气味。';
/** 阅读页扩展偏好键（与 ReaderPage.loadReaderExtras 保持同一套键名） */
const PREF_TEXT_WEIGHT_B: string = 'reader.textWeight.b';
const PREF_TEXT_ALIGN_B: string = 'reader.textAlign.b';
const PREF_ONE_HAND_B: string = 'reader.oneHand.b';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 体检页撤销快照：版式快照 + 扩展阅读偏好（这些偏好不落在 AppSettings 里） */
class CheckupUndoSnapshot {
  layout: AppSettings;
  textWeight: number = 0;
  textAlignMode: number = 0;
  oneHand: boolean = false;
  restReminderEnabled: boolean = true;
  restReminderMinutes: number = 40;
  eyeOn: boolean = false;
  eyeAutoNight: boolean = false;
  eyeSchedule: boolean = false;

  constructor(layout: AppSettings) {
    this.layout = layout;
  }
}

@Entry
@Component
struct ReadingCheckupPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  @State private vm: SettingsViewModel = new SettingsViewModel(new PrefsSettingsStore());
  @State private report: CheckupReport = new CheckupReport();
  /** 展示顺序：建议调整 → 提示 → 通过（未通过项置顶） */
  @State private ordered: CheckupIssue[] = [];
  @State private preset: string = 'standard';
  @State private prescription: ReadingPrescription = new ReadingPrescription();
  @State private codeInput: string = '';
  @State private canUndo: boolean = false;
  private undoSnapshot: CheckupUndoSnapshot | null = null;

  /** 扩展阅读偏好（体检读取 + 应用处方/建议时回写） */
  @State private textWeight: number = 0;
  @State private textAlignMode: number = 0;
  @State private oneHand: boolean = false;
  @State private restReminderEnabled: boolean = true;
  @State private restReminderMinutes: number = 40;
  @State private eyeOn: boolean = false;
  @State private eyeAutoNight: boolean = false;
  @State private eyeSchedule: boolean = false;
  @State private autoTurnOn: boolean = false;
  @State private autoTurnSeconds: number = 10;

  aboutToAppear(): void {
    this.vm.load();
    this.undoSnapshot = null;
    this.canUndo = false;
    this.refresh(false);
    this.loadExtras();
  }

  /** 读取阅读页扩展偏好（字重/对齐/单手/休息提醒/护眼/自动翻页镜像） */
  private async loadExtras(): Promise<void> {
    const ctx: common.Context = getContext(this) as common.Context;
    try {
      const tw: number = await AppPrefs.getNumber(ctx, PREF_TEXT_WEIGHT_B, 0);
      this.textWeight = Math.max(0, Math.min(2, Math.round(tw)));
      const ta: number = await AppPrefs.getNumber(ctx, PREF_TEXT_ALIGN_B, 0);
      this.textAlignMode = ta === 1 ? 1 : 0;
      const oh: number = await AppPrefs.getNumber(ctx, PREF_ONE_HAND_B, 0);
      this.oneHand = oh !== 0;
      const re: number = await AppPrefs.getNumber(ctx, KEY_REST_REMINDER_ENABLED + '.b', 1);
      this.restReminderEnabled = re !== 0;
      const rmText: string = await AppPrefs.getString(ctx, KEY_REST_REMINDER_MINUTES, '40');
      const rm: number = Number(rmText);
      this.restReminderMinutes = Number.isFinite(rm)
        ? Math.max(CHECKUP_REST_MINUTES_MIN, Math.min(CHECKUP_REST_MINUTES_MAX, Math.round(rm)))
        : CHECKUP_REST_MINUTES_SUGGEST;
      this.eyeOn = (await AppPrefs.getNumber(ctx, PREF_EYE_ON, 0)) === 1;
      this.eyeAutoNight = (await AppPrefs.getNumber(ctx, PREF_EYE_AUTO_NIGHT, 0)) === 1;
      this.eyeSchedule = (await AppPrefs.getNumber(ctx, PREF_EYE_SCHEDULE, 0)) === 1;
      const autoOn: boolean | undefined = AppStorage.get<boolean>(CHECKUP_AUTO_TURN_ON_KEY);
      this.autoTurnOn = autoOn === true;
      const autoSec: number | undefined = AppStorage.get<number>(CHECKUP_AUTO_TURN_SECONDS_KEY);
      this.autoTurnSeconds = autoSec !== undefined ? autoSec : 10;
    } catch (e) {
      // 读不出来就按默认值体检，不影响使用
    }
    this.refresh(false);
  }

  private palette(): CheckupPalette {
    const p = this.vm.previewPalette();
    return new CheckupPalette(p.background, p.text, p.isDark);
  }

  private checkupSettings(): CheckupSettings {
    return new CheckupSettings(this.vm.fontSize, this.vm.lineSpacing, this.vm.paragraphSpacing,
      this.vm.letterSpacing, this.vm.pagePadding, this.vm.backgroundImageUri,
      this.textWeight, this.textAlignMode, this.oneHand,
      this.restReminderEnabled, this.restReminderMinutes,
      this.eyeOn, this.eyeAutoNight, this.eyeSchedule,
      this.autoTurnOn, this.autoTurnSeconds);
  }

  /** 展示排序：未通过 → 提示 → 通过（同类保持原顺序） */
  private orderItems(items: CheckupIssue[]): CheckupIssue[] {
    const out: CheckupIssue[] = [];
    for (let rank: number = 0; rank < 3; rank++) {
      for (let i: number = 0; i < items.length; i++) {
        const it: CheckupIssue = items[i];
        const r: number = !it.passed ? 0 : (it.severity === 'info' ? 1 : 2);
        if (r === rank) {
          out.push(it);
        }
      }
    }
    return out;
  }

  private refresh(rebuildPrescription: boolean): void {
    const maxWidth: number = readerMaxWidthFor(this.winWidth);
    this.report = evaluateCheckup(this.checkupSettings(), this.winWidth, this.palette(),
      this.vm.backgroundImageUri.length > 0, maxWidth);
    this.ordered = this.orderItems(this.report.items);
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
      const snap: CheckupUndoSnapshot = new CheckupUndoSnapshot(this.vm.snapshot());
      snap.textWeight = this.textWeight;
      snap.textAlignMode = this.textAlignMode;
      snap.oneHand = this.oneHand;
      snap.restReminderEnabled = this.restReminderEnabled;
      snap.restReminderMinutes = this.restReminderMinutes;
      snap.eyeOn = this.eyeOn;
      snap.eyeAutoNight = this.eyeAutoNight;
      snap.eyeSchedule = this.eyeSchedule;
      this.undoSnapshot = snap;
      this.canUndo = true;
    }
  }

  private markChanged(): void {
    AppStorage.setOrCreate<number>(READER_SETTINGS_CHANGED_KEY, Date.now());
  }

  /**
   * 写入一项扩展阅读偏好（落盘 + 广播 + 本地状态）。
   * field 取值与 CheckupIssue.fixField / ReadingPrescription 字段名一致，value 用 0/1 表示开关。
   */
  private applyExtraField(field: string, value: number): void {
    const ctx: common.Context = getContext(this) as common.Context;
    if (field === 'textWeight') {
      this.textWeight = Math.max(0, Math.min(2, Math.round(value)));
      AppPrefs.setNumber(ctx, PREF_TEXT_WEIGHT_B, this.textWeight).catch((): void => {});
      SettingsBridge.notify(PREF_TEXT_WEIGHT_B, `${this.textWeight}`);
    } else if (field === 'textAlign') {
      this.textAlignMode = value === 1 ? 1 : 0;
      AppPrefs.setNumber(ctx, PREF_TEXT_ALIGN_B, this.textAlignMode).catch((): void => {});
      SettingsBridge.notify(PREF_TEXT_ALIGN_B, `${this.textAlignMode}`);
    } else if (field === 'oneHand') {
      this.oneHand = value !== 0;
      AppPrefs.setNumber(ctx, PREF_ONE_HAND_B, this.oneHand ? 1 : 0).catch((): void => {});
      SettingsBridge.notify(KEY_READER_ONE_HAND + '.b', this.oneHand ? '1' : '0');
    } else if (field === 'restReminderEnabled') {
      this.restReminderEnabled = value !== 0;
      AppPrefs.setNumber(ctx, KEY_REST_REMINDER_ENABLED + '.b', this.restReminderEnabled ? 1 : 0)
        .catch((): void => {});
      SettingsBridge.notify(KEY_REST_REMINDER_ENABLED + '.b', this.restReminderEnabled ? '1' : '0');
    } else if (field === 'restReminderMinutes') {
      const m: number = Math.max(CHECKUP_REST_MINUTES_MIN,
        Math.min(CHECKUP_REST_MINUTES_MAX, Math.round(value)));
      this.restReminderMinutes = m;
      AppPrefs.setString(ctx, KEY_REST_REMINDER_MINUTES, `${m}`).catch((): void => {});
      SettingsBridge.notify(KEY_REST_REMINDER_MINUTES, `${m}`);
    } else if (field === 'eyeOn') {
      this.eyeOn = value !== 0;
      AppPrefs.setNumber(ctx, PREF_EYE_ON, this.eyeOn ? 1 : 0).catch((): void => {});
    } else if (field === 'eyeAutoNight') {
      this.eyeAutoNight = value !== 0;
      AppPrefs.setNumber(ctx, PREF_EYE_AUTO_NIGHT, this.eyeAutoNight ? 1 : 0).catch((): void => {});
    } else if (field === 'eyeSchedule') {
      this.eyeSchedule = value !== 0;
      AppPrefs.setNumber(ctx, PREF_EYE_SCHEDULE, this.eyeSchedule ? 1 : 0).catch((): void => {});
    }
  }

  /** 把处方的扩展阅读偏好逐项写入（处方来自当前设置时等于原样回写） */
  private applyPrescriptionExtras(p: ReadingPrescription): void {
    this.applyExtraField('textWeight', p.textWeight);
    this.applyExtraField('textAlign', p.textAlign);
    this.applyExtraField('oneHand', p.oneHand ? 1 : 0);
    this.applyExtraField('restReminderEnabled', p.restReminderEnabled ? 1 : 0);
    this.applyExtraField('restReminderMinutes', p.restReminderMinutes);
    this.applyExtraField('eyeOn', p.eyeOn ? 1 : 0);
    this.applyExtraField('eyeAutoNight', p.eyeAutoNight ? 1 : 0);
    this.applyExtraField('eyeSchedule', p.eyeSchedule ? 1 : 0);
  }

  private applyPrescription(p: ReadingPrescription): void {
    this.rememberUndo();
    this.vm.setFontSize(p.fontSize);
    this.vm.setLineSpacing(p.lineSpacing);
    this.vm.setParagraphSpacing(p.paragraphSpacing);
    this.vm.setLetterSpacing(p.letterSpacing);
    this.vm.setPagePadding(p.pagePadding);
    this.vm.save();
    this.applyPrescriptionExtras(p);
    this.markChanged();
    this.refresh(false);
    ToastHelper.short('已应用阅读处方，返回阅读页生效');
  }

  /** 按 fixField 应用单项建议（不弹 Toast，供单项与「全部采用」共用） */
  private applyFixNoToast(issue: CheckupIssue): void {
    const field: string = issue.fixField;
    if (field === 'fontSize') {
      this.vm.setFontSize(issue.fixValue);
    } else if (field === 'lineSpacing') {
      this.vm.setLineSpacing(issue.fixValue);
    } else if (field === 'paragraphSpacing') {
      this.vm.setParagraphSpacing(issue.fixValue);
    } else if (field === 'letterSpacing') {
      this.vm.setLetterSpacing(issue.fixValue);
    } else if (field === 'pagePadding') {
      this.vm.setPagePadding(issue.fixValue);
    } else {
      this.applyExtraField(field, issue.fixValue);
    }
  }

  private applyIssueFix(issue: CheckupIssue): void {
    if (issue.fixField.length === 0) {
      return;
    }
    this.rememberUndo();
    this.applyFixNoToast(issue);
    this.vm.save();
    this.markChanged();
    this.refresh(true);
    ToastHelper.short('已采用建议');
  }

  /** 可一键采用的建议条数（未通过且带 fixField） */
  private fixableCount(): number {
    let n: number = 0;
    for (let i: number = 0; i < this.report.items.length; i++) {
      const it: CheckupIssue = this.report.items[i];
      if (!it.passed && it.fixField.length > 0) {
        n++;
      }
    }
    return n;
  }

  /**
   * 全部采用建议：只改带 fixField 的未通过项，不自动改「需用户自己选」的项（如换主题）。
   * 每行字数的建议值依赖最终边距/字号，放到最后应用，避免被其它项覆盖。
   */
  private applyAllSuggestions(): void {
    const fixes: CheckupIssue[] = [];
    for (let i: number = 0; i < this.report.items.length; i++) {
      const it: CheckupIssue = this.report.items[i];
      if (!it.passed && it.fixField.length > 0) {
        fixes.push(it);
      }
    }
    if (fixes.length === 0) {
      ToastHelper.short('当前没有可一键采用的建议');
      return;
    }
    this.rememberUndo();
    for (let i: number = 0; i < fixes.length; i++) {
      if (fixes[i].id !== 'line_length') {
        this.applyFixNoToast(fixes[i]);
      }
    }
    for (let i: number = 0; i < fixes.length; i++) {
      if (fixes[i].id === 'line_length') {
        this.applyFixNoToast(fixes[i]);
      }
    }
    this.vm.save();
    this.markChanged();
    this.refresh(true);
    ToastHelper.short(`已采用 ${fixes.length} 项建议`);
  }

  private undo(): void {
    const snap: CheckupUndoSnapshot | null = this.undoSnapshot;
    if (snap === null) {
      return;
    }
    const layout: AppSettings = snap.layout;
    this.vm.setFontSize(layout.fontSize);
    this.vm.setLineSpacing(layout.lineSpacing);
    this.vm.setParagraphSpacing(layout.paragraphSpacing);
    this.vm.setLetterSpacing(layout.letterSpacing);
    this.vm.setPagePadding(layout.pagePadding);
    this.vm.save();
    this.applyExtraField('textWeight', snap.textWeight);
    this.applyExtraField('textAlign', snap.textAlignMode);
    this.applyExtraField('oneHand', snap.oneHand ? 1 : 0);
    this.applyExtraField('restReminderEnabled', snap.restReminderEnabled ? 1 : 0);
    this.applyExtraField('restReminderMinutes', snap.restReminderMinutes);
    this.applyExtraField('eyeOn', snap.eyeOn ? 1 : 0);
    this.applyExtraField('eyeAutoNight', snap.eyeAutoNight ? 1 : 0);
    this.applyExtraField('eyeSchedule', snap.eyeSchedule ? 1 : 0);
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
      ToastHelper.short('先粘贴 LD1- 或 LD2- 开头的处方码');
      return;
    }
    const decoded: ReadingPrescription | null = decodePrescription(text);
    if (decoded === null) {
      ToastHelper.short('处方码无效（需 LD1- / LD2- 开头且内容完整）');
      return;
    }
    const p: ReadingPrescription = decoded;
    if (p.version < 2) {
      // 旧版 LD1- 只含版式：阅读偏好按当前设置补齐，应用时保持用户现有开关不变
      const cur: ReadingPrescription = buildPrescriptionFromChoice(this.checkupSettings(), p.preset);
      p.textWeight = cur.textWeight;
      p.textAlign = cur.textAlign;
      p.oneHand = cur.oneHand;
      p.restReminderEnabled = cur.restReminderEnabled;
      p.restReminderMinutes = cur.restReminderMinutes;
      p.eyeOn = cur.eyeOn;
      p.eyeAutoNight = cur.eyeAutoNight;
      p.eyeSchedule = cur.eyeSchedule;
      p.version = 2;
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

  private weightLabel(weight: number): string {
    if (weight === 2) {
      return '加粗';
    }
    if (weight === 1) {
      return '中等';
    }
    return '默认';
  }

  private extrasSummary(p: ReadingPrescription): string {
    const rest: string = p.restReminderEnabled ? `每 ${p.restReminderMinutes} 分钟` : '关闭';
    return `阅读偏好：字重 ${this.weightLabel(p.textWeight)} · ${p.textAlign === 1 ? '两端对齐' : '左对齐'} · 单手${p.oneHand ? '开' : '关'} · 休息提醒${rest}`;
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
    return estimateCharsPerLine(s, this.winWidth, readerMaxWidthFor(this.winWidth));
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
        Text(this.extrasSummary(this.prescription))
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 2 })
        Row({ space: 8 }) {
          Button('应用当前处方')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onPrimary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .backgroundColor(this.colors.primary)
            .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
            .onClick((): void => { this.applyPrescription(this.prescription); })
          Button('复制处方码')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.primary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .backgroundColor(this.colors.surfaceContainerHigh)
            .onClick((): void => { this.copyPrescriptionCode(); })
          if (this.canUndo) {
            Button('撤销')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .height(HMOS_TOUCH_TARGET_MIN)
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
        TextInput({ text: this.codeInput, placeholder: '粘贴 LD1- / LD2- 处方码' })
          .layoutWeight(1)
          .height(HMOS_TOUCH_TARGET_MIN)
          .fontSize(HMOS_FONT_CAPTION_M)
          .onChange((v: string): void => { this.codeInput = v; })
        Button('导入')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onPrimary)
          .height(HMOS_TOUCH_TARGET_MIN)
          .backgroundColor(this.colors.secondary)
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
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
      this.sectionTitle('当前设置体检', `按屏幕宽度 ${this.winWidth}vp（正文限宽后）与当前主题对比度检查`)
      if (this.fixableCount() > 0) {
        Row() {
          Text(`有 ${this.fixableCount()} 项可一键调整`)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .layoutWeight(1)
          Button('全部采用建议')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onPrimary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .backgroundColor(this.colors.primary)
            .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
            .onClick((): void => { this.applyAllSuggestions(); })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ bottom: 6 })
      }
      ForEach(this.ordered, (item: CheckupIssue) => {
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
              .margin({ top: 4, left: 56 })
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
                  .height(HMOS_TOUCH_TARGET_MIN)
                  .backgroundColor(this.colors.surfaceContainerHigh)
                  .margin({ left: 8 })
                  .onClick((): void => { this.applyIssueFix(item); })
              }
            }
            .width('100%')
            .margin({ top: 4, left: 56 })
            .alignItems(VerticalAlign.Center)
          } else if (item.passed && item.severity === 'info' && item.fixField.length > 0
            && item.suggestion.length > 0) {
            // 提示级但带一键入口（如单手模式/休息提醒未开）：允许用户直接采用，不自动改
            Row() {
              Text(item.suggestion)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .layoutWeight(1)
              Button('去开启')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.primary)
                .height(HMOS_TOUCH_TARGET_MIN)
                .backgroundColor(this.colors.surfaceContainerHigh)
                .margin({ left: 8 })
                .onClick((): void => { this.applyIssueFix(item); })
            }
            .width('100%')
            .margin({ top: 4, left: 56 })
            .alignItems(VerticalAlign.Center)
          }
        }
        .width('100%')
        .padding({ top: 8, bottom: 8 })
        .border({ width: { bottom: 1 }, color: this.colors.outlineVariant })
      }, (item: CheckupIssue) => `${item.id}|${item.passed}|${item.severity}|${item.value}|${item.detail}|${item.suggestion}|${item.fixField}|${item.fixValue}`)
      Text(`通过 ${this.report.passedCount} 项，建议调整 ${this.report.warnCount} 项，提示 ${this.report.infoCount} 项。体检结果只保存在本机，不联网。`)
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
