/**
 * 阅读体检：版式建议与阅读处方（纯逻辑，无 UI/平台依赖）。
 *
 * 处方格式约定：
 *   · 旧版 LD1-<base64url(JSON)>：v:1，只含 5 个版式数值 + preset（继续可解码）。
 *   · 新版 LD2-<base64url(JSON)>：v:2，在 v1 字段基础上追加字重/对齐/单手/休息提醒/护眼等可选字段。
 *   例：{"v":2,"fontSize":22,"lineSpacing":1.9,"paragraphSpacing":-1,
 *        "pagePadding":20,"letterSpacing":0,"preset":"standard",
 *        "textWeight":0,"textAlign":0,"oneHand":false,...}
 *   只含阅读偏好，不含书籍/正文/账号。
 */

import { ThemeTokens } from '../theme/ThemeTokens';

export const CHECKUP_TARGET_CHARS_MIN: number = 14;
export const CHECKUP_TARGET_CHARS_MAX: number = 32;
export const CHECKUP_LINE_SPACING_MIN: number = 1.6;
export const CHECKUP_LINE_SPACING_MAX: number = 2.4;
export const CHECKUP_FONT_SIZE_MIN: number = 12;
export const CHECKUP_FONT_SIZE_MAX: number = 40;
export const CHECKUP_LINE_SPACING_LIMIT_MIN: number = 1.0;
export const CHECKUP_LINE_SPACING_LIMIT_MAX: number = 3.0;
export const CHECKUP_PARAGRAPH_MIN: number = -1;
export const CHECKUP_PARAGRAPH_MAX: number = 32;
export const CHECKUP_PAGE_PADDING_MIN: number = 8;
export const CHECKUP_PAGE_PADDING_MAX: number = 64;
export const CHECKUP_LETTER_SPACING_MIN: number = -2;
export const CHECKUP_LETTER_SPACING_MAX: number = 8;
export const CHECKUP_PRESCRIPTION_PREFIX: string = 'LD1-';
/** v2 处方前缀（新增阅读偏好字段）；decodePrescription 同时兼容 LD1- 与 LD2- */
export const CHECKUP_PRESCRIPTION_PREFIX_V2: string = 'LD2-';
export const CHECKUP_PRESCRIPTION_VERSION: number = 2;

/** 正文限宽断点（与 theme/HmosTokens 的 HMOS_BREAKPOINT_* 同值，核心层不引 UI 主题） */
export const CHECKUP_BREAKPOINT_SM: number = 600;
export const CHECKUP_BREAKPOINT_MD: number = 840;
export const CHECKUP_BREAKPOINT_XL: number = 1440;
export const CHECKUP_READER_MAX_WIDTH_SM: number = 720;
export const CHECKUP_READER_MAX_WIDTH_MD: number = 780;
export const CHECKUP_READER_MAX_WIDTH_XL: number = 900;

/** 休息提醒间隔（分钟）的合理范围，与阅读页读取时的夹取口径一致 */
export const CHECKUP_REST_MINUTES_MIN: number = 10;
export const CHECKUP_REST_MINUTES_MAX: number = 180;
export const CHECKUP_REST_MINUTES_SUGGEST: number = 40;
/** 自动翻页间隔（秒）过短的提示阈值 */
export const CHECKUP_AUTO_TURN_SHORT_SECONDS: number = 5;

/**
 * 自动翻页是阅读页会话态（不落盘），阅读页把它镜像到 AppStorage 供体检页读取。
 * 键名集中在核心层，避免两个页面各写一份字面量。
 */
export const CHECKUP_AUTO_TURN_ON_KEY: string = 'readerAutoTurnOn';
export const CHECKUP_AUTO_TURN_SECONDS_KEY: string = 'readerAutoTurnSeconds';

/** 体检读取的设置子集（由页面显式构造，ArkTS 不支持结构化类型隐式转换） */
export class CheckupSettings {
  fontSize: number = 22;
  lineSpacing: number = 1.9;
  paragraphSpacing: number = -1;
  letterSpacing: number = 0;
  pagePadding: number = 20;
  backgroundImageUri: string = '';
  /** 字重：0 默认 / 1 中等 / 2 加粗（reader.textWeight.b） */
  textWeight: number = 0;
  /** 对齐：0 默认左对齐 / 1 两端对齐（reader.textAlign.b） */
  textAlign: number = 0;
  /** 单手模式开关（reader.oneHand.b） */
  oneHand: boolean = false;
  /** 连续阅读休息提醒（reader.restReminder.enabled.b / reader.restReminder.minutes） */
  restReminderEnabled: boolean = true;
  restReminderMinutes: number = 40;
  /** 护眼滤光（eyeProtectionOn / eyeProtectionAutoNight / eyeProtectionSchedule） */
  eyeOn: boolean = false;
  eyeAutoNight: boolean = false;
  eyeSchedule: boolean = false;
  /** 自动翻页（阅读页会话态，镜像到 AppStorage；未开启时不参与判定） */
  autoTurnOn: boolean = false;
  autoTurnSeconds: number = 10;

  constructor(fontSize: number = 22, lineSpacing: number = 1.9,
    paragraphSpacing: number = -1, letterSpacing: number = 0,
    pagePadding: number = 20, backgroundImageUri: string = '',
    textWeight: number = 0, textAlign: number = 0, oneHand: boolean = false,
    restReminderEnabled: boolean = true, restReminderMinutes: number = 40,
    eyeOn: boolean = false, eyeAutoNight: boolean = false, eyeSchedule: boolean = false,
    autoTurnOn: boolean = false, autoTurnSeconds: number = 10) {
    this.fontSize = fontSize;
    this.lineSpacing = lineSpacing;
    this.paragraphSpacing = paragraphSpacing;
    this.letterSpacing = letterSpacing;
    this.pagePadding = pagePadding;
    this.backgroundImageUri = backgroundImageUri;
    this.textWeight = textWeight;
    this.textAlign = textAlign;
    this.oneHand = oneHand;
    this.restReminderEnabled = restReminderEnabled;
    this.restReminderMinutes = restReminderMinutes;
    this.eyeOn = eyeOn;
    this.eyeAutoNight = eyeAutoNight;
    this.eyeSchedule = eyeSchedule;
    this.autoTurnOn = autoTurnOn;
    this.autoTurnSeconds = autoTurnSeconds;
  }
}

export class CheckupPalette {
  background: number = ThemeTokens.forDark(false).surface;
  text: number = ThemeTokens.forDark(false).onSurface;
  isDark: boolean = false;

  constructor(background: number = ThemeTokens.forDark(false).surface,
    text: number = ThemeTokens.forDark(false).onSurface, isDark: boolean = false) {
    this.background = background;
    this.text = text;
    this.isDark = isDark;
  }
}

export class ReadingPrescription {
  fontSize: number = 22;
  lineSpacing: number = 1.9;
  paragraphSpacing: number = -1;
  pagePadding: number = 20;
  letterSpacing: number = 0;
  preset: string = 'standard';
  /** 处方来源版本：1 = 旧版 LD1-（只含版式数值，应用时不动阅读偏好）；2 = LD2- */
  version: number = CHECKUP_PRESCRIPTION_VERSION;
  /** v2 新增：阅读偏好（不随三档版式变化，按当前值原样带入处方） */
  textWeight: number = 0;
  textAlign: number = 0;
  oneHand: boolean = false;
  restReminderEnabled: boolean = true;
  restReminderMinutes: number = 40;
  eyeOn: boolean = false;
  eyeAutoNight: boolean = false;
  eyeSchedule: boolean = false;

  constructor(src?: ReadingPrescription) {
    if (src !== undefined) {
      this.fontSize = src.fontSize;
      this.lineSpacing = src.lineSpacing;
      this.paragraphSpacing = src.paragraphSpacing;
      this.pagePadding = src.pagePadding;
      this.letterSpacing = src.letterSpacing;
      this.preset = src.preset;
      this.version = src.version;
      this.textWeight = src.textWeight;
      this.textAlign = src.textAlign;
      this.oneHand = src.oneHand;
      this.restReminderEnabled = src.restReminderEnabled;
      this.restReminderMinutes = src.restReminderMinutes;
      this.eyeOn = src.eyeOn;
      this.eyeAutoNight = src.eyeAutoNight;
      this.eyeSchedule = src.eyeSchedule;
    }
  }

  clone(): ReadingPrescription {
    return new ReadingPrescription(this);
  }
}

export class CheckupIssue {
  id: string = '';
  title: string = '';
  value: string = '';
  passed: boolean = true;
  severity: string = 'ok';
  detail: string = '';
  suggestion: string = '';
  /** 可直接写入的设置字段名；空串 = 需要用户自行选择（如换主题） */
  fixField: string = '';
  fixValue: number = 0;

  constructor(id: string = '', title: string = '', value: string = '',
    passed: boolean = true, severity: string = 'ok', detail: string = '',
    suggestion: string = '', fixField: string = '', fixValue: number = 0) {
    this.id = id;
    this.title = title;
    this.value = value;
    this.passed = passed;
    this.severity = severity;
    this.detail = detail;
    this.suggestion = suggestion;
    this.fixField = fixField;
    this.fixValue = fixValue;
  }
}

export class CheckupReport {
  items: CheckupIssue[] = [];
  charsPerLine: number = 0;
  contrast: number = 0;
  passedCount: number = 0;
  warnCount: number = 0;
  /** 提示级（severity='info'）条数：不计入通过/建议调整 */
  infoCount: number = 0;
}

function clampNum(value: number, min: number, max: number): number {
  if (!Number.isFinite(value)) {
    return min;
  }
  if (value < min) {
    return min;
  }
  if (value > max) {
    return max;
  }
  return value;
}

/** 数值兜底：旧调用方（或旧测试）没传的字段按默认值处理 */
function numOr(value: number, def: number): number {
  return Number.isFinite(value) ? value : def;
}

/**
 * 与阅读页 ReaderPage.readerMaxWidth() 同一口径：正文最大宽度（vp）。
 * 手机返回 Number.MAX_SAFE_INTEGER（不限宽）；平板/折叠屏按断点收窄。
 */
export function readerMaxWidthFor(winWidthVp: number): number {
  if (winWidthVp >= CHECKUP_BREAKPOINT_XL) {
    return CHECKUP_READER_MAX_WIDTH_XL;
  }
  if (winWidthVp >= CHECKUP_BREAKPOINT_MD) {
    return CHECKUP_READER_MAX_WIDTH_MD;
  }
  if (winWidthVp >= CHECKUP_BREAKPOINT_SM) {
    return CHECKUP_READER_MAX_WIDTH_SM;
  }
  return Number.MAX_SAFE_INTEGER;
}

function round1(value: number): number {
  return Math.round(value * 10) / 10;
}

function channel(v: number): number {
  const c: number = clampNum(v, 0, 255) / 255;
  return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
}

/** 两个 ARGB 色值的 WCAG 对比度（忽略 alpha，自定义背景按不透明算） */
export function contrastRatio(fg: number, bg: number): number {
  const fr: number = (fg >>> 16) & 0xFF;
  const fgG: number = (fg >>> 8) & 0xFF;
  const fb: number = fg & 0xFF;
  const br: number = (bg >>> 16) & 0xFF;
  const bgG: number = (bg >>> 8) & 0xFF;
  const bb: number = bg & 0xFF;
  const l1: number = 0.2126 * channel(fr) + 0.7152 * channel(fgG) + 0.0722 * channel(fb);
  const l2: number = 0.2126 * channel(br) + 0.7152 * channel(bgG) + 0.0722 * channel(bb);
  const light: number = Math.max(l1, l2);
  const dark: number = Math.min(l1, l2);
  const ratio: number = (light + 0.05) / (dark + 0.05);
  return Math.round(ratio * 100) / 100;
}

/**
 * 估算每行中文字数：可用宽度 ÷ (字号 + 字间距)。
 * maxWidthVp > 0 时先按正文限宽收窄（与阅读页 readerMaxWidth() 同口径），
 * 避免平板/折叠屏按整屏宽把 30 字/行误判成 40+ 字/行。
 */
export function estimateCharsPerLine(settings: CheckupSettings, screenWidthVp: number,
  maxWidthVp: number = 0): number {
  const width: number = maxWidthVp > 0 ? Math.min(screenWidthVp, maxWidthVp) : screenWidthVp;
  const usable: number = Math.max(0, width - settings.pagePadding * 2);
  const charWidth: number = Math.max(1, settings.fontSize + settings.letterSpacing);
  return Math.floor(usable / charWidth);
}

/** 由当前设置生成三档版式处方 */
export function buildPrescriptionFromChoice(base: CheckupSettings, preset: string): ReadingPrescription {
  const p = new ReadingPrescription();
  const fontSize: number = clampNum(base.fontSize, CHECKUP_FONT_SIZE_MIN, CHECKUP_FONT_SIZE_MAX);
  const lineSpacing: number = clampNum(base.lineSpacing,
    CHECKUP_LINE_SPACING_LIMIT_MIN, CHECKUP_LINE_SPACING_LIMIT_MAX);
  const paragraph: number = clampNum(base.paragraphSpacing,
    CHECKUP_PARAGRAPH_MIN, CHECKUP_PARAGRAPH_MAX);
  const padding: number = clampNum(base.pagePadding,
    CHECKUP_PAGE_PADDING_MIN, CHECKUP_PAGE_PADDING_MAX);
  const letter: number = clampNum(base.letterSpacing,
    CHECKUP_LETTER_SPACING_MIN, CHECKUP_LETTER_SPACING_MAX);
  // v2：阅读偏好按当前值原样带入处方（三档只改版式，不改这些开关）
  p.textWeight = Math.max(0, Math.min(2, Math.round(numOr(base.textWeight, 0))));
  p.textAlign = numOr(base.textAlign, 0) === 1 ? 1 : 0;
  p.oneHand = base.oneHand === true;
  p.restReminderEnabled = base.restReminderEnabled !== false;
  p.restReminderMinutes = clampNum(Math.round(numOr(base.restReminderMinutes, CHECKUP_REST_MINUTES_SUGGEST)),
    CHECKUP_REST_MINUTES_MIN, CHECKUP_REST_MINUTES_MAX);
  p.eyeOn = base.eyeOn === true;
  p.eyeAutoNight = base.eyeAutoNight === true;
  p.eyeSchedule = base.eyeSchedule === true;
  if (preset === 'compact') {
    p.preset = 'compact';
    p.fontSize = clampNum(Math.round(fontSize - 2), CHECKUP_FONT_SIZE_MIN, CHECKUP_FONT_SIZE_MAX);
    p.lineSpacing = round1(clampNum(lineSpacing - 0.2,
      CHECKUP_LINE_SPACING_LIMIT_MIN, CHECKUP_LINE_SPACING_LIMIT_MAX));
    p.paragraphSpacing = paragraph < 0 ? -1 : clampNum(Math.round(paragraph - 2),
      CHECKUP_PARAGRAPH_MIN, CHECKUP_PARAGRAPH_MAX);
    p.pagePadding = clampNum(Math.round(padding - 4),
      CHECKUP_PAGE_PADDING_MIN, CHECKUP_PAGE_PADDING_MAX);
    p.letterSpacing = letter;
  } else if (preset === 'loose') {
    p.preset = 'loose';
    p.fontSize = clampNum(Math.round(fontSize + 2), CHECKUP_FONT_SIZE_MIN, CHECKUP_FONT_SIZE_MAX);
    p.lineSpacing = round1(clampNum(lineSpacing + 0.2,
      CHECKUP_LINE_SPACING_LIMIT_MIN, CHECKUP_LINE_SPACING_LIMIT_MAX));
    p.paragraphSpacing = paragraph < 0 ? 12 : clampNum(Math.round(paragraph + 4),
      CHECKUP_PARAGRAPH_MIN, CHECKUP_PARAGRAPH_MAX);
    p.pagePadding = clampNum(Math.round(padding + 4),
      CHECKUP_PAGE_PADDING_MIN, CHECKUP_PAGE_PADDING_MAX);
    p.letterSpacing = letter;
  } else {
    // standard：跟随当前设置；当前值都在舒适区间时保持不动，避免「体检反而改坏」
    p.preset = 'standard';
    p.fontSize = fontSize;
    p.lineSpacing = lineSpacing;
    p.paragraphSpacing = paragraph;
    p.pagePadding = padding;
    p.letterSpacing = letter;
  }
  return p;
}

/** 体检清单：每项都给出是否通过 + 可选的一键修复值；maxWidthVp > 0 时按正文限宽口径估算 */
export function evaluateCheckup(settings: CheckupSettings, screenWidthVp: number,
  palette: CheckupPalette, hasBackgroundImage: boolean = false,
  maxWidthVp: number = 0): CheckupReport {
  const report = new CheckupReport();
  // 与阅读页同口径：平板/折叠屏正文限宽后实际行宽更窄
  const effectiveWidth: number = maxWidthVp > 0 ? Math.min(screenWidthVp, maxWidthVp) : screenWidthVp;
  const chars: number = estimateCharsPerLine(settings, effectiveWidth);
  report.charsPerLine = chars;

  // 1. 每行字数
  if (chars >= CHECKUP_TARGET_CHARS_MIN && chars <= CHECKUP_TARGET_CHARS_MAX) {
    report.items.push(new CheckupIssue('line_length', '每行字数', `${chars} 字`,
      true, 'ok', `处于中文长文舒适区间（${CHECKUP_TARGET_CHARS_MIN}~${CHECKUP_TARGET_CHARS_MAX} 字）`, '', '', 0));
  } else if (chars < CHECKUP_TARGET_CHARS_MIN) {
    const cw: number = Math.max(1, settings.fontSize + settings.letterSpacing);
    const maxPadForMin: number = Math.floor((effectiveWidth - CHECKUP_TARGET_CHARS_MIN * cw) / 2);
    let fixField: string = 'pagePadding';
    let fixValue: number = settings.pagePadding;
    if (maxPadForMin >= CHECKUP_PAGE_PADDING_MIN && settings.pagePadding > maxPadForMin) {
      // 减少边距就能让每行达到下限（直接给到刚好达标的最小改动，避免反复点“采用建议”）
      fixField = 'pagePadding';
      fixValue = clampNum(maxPadForMin, CHECKUP_PAGE_PADDING_MIN, CHECKUP_PAGE_PADDING_MAX);
    } else {
      // 边距已到下限仍不够：按当前边距计算能达标的最大字号；不能只减 2（可能永远到不了）
      const maxFont: number = Math.floor((effectiveWidth - settings.pagePadding * 2)
        / CHECKUP_TARGET_CHARS_MIN) - settings.letterSpacing;
      fixField = 'fontSize';
      fixValue = clampNum(Math.floor(maxFont), CHECKUP_FONT_SIZE_MIN, CHECKUP_FONT_SIZE_MAX);
    }
    report.items.push(new CheckupIssue('line_length', '每行字数', `${chars} 字`,
      false, 'warn', '每行字数偏少，视线频繁换行容易累',
      `适当减小字号或左右页边距，让每行约 ${CHECKUP_TARGET_CHARS_MIN}~${CHECKUP_TARGET_CHARS_MAX} 字`,
      fixField, fixValue));
  } else {
    const cw: number = Math.max(1, settings.fontSize + settings.letterSpacing);
    let fixField: string = 'pagePadding';
    let fixValue: number = settings.pagePadding;
    let pad: number = settings.pagePadding;
    while (pad < CHECKUP_PAGE_PADDING_MAX
      && Math.floor(Math.max(0, effectiveWidth - pad * 2) / cw) > CHECKUP_TARGET_CHARS_MAX) {
      pad += 1;
    }
    if (Math.floor(Math.max(0, effectiveWidth - pad * 2) / cw) <= CHECKUP_TARGET_CHARS_MAX) {
      fixField = 'pagePadding';
      fixValue = pad;
    } else {
      let fs: number = settings.fontSize;
      while (fs < CHECKUP_FONT_SIZE_MAX
        && Math.floor(Math.max(0, effectiveWidth - settings.pagePadding * 2)
          / Math.max(1, fs + settings.letterSpacing)) > CHECKUP_TARGET_CHARS_MAX) {
        fs += 1;
      }
      fixField = 'fontSize';
      fixValue = fs;
    }
    report.items.push(new CheckupIssue('line_length', '每行字数', `${chars} 字`,
      false, 'warn', '每行字数偏多，回读下一行时容易串行',
      '适当增大左右页边距或字号，缩短每行长度',
      fixField, clampNum(fixValue, fixField === 'fontSize'
        ? CHECKUP_FONT_SIZE_MIN : CHECKUP_PAGE_PADDING_MIN,
        fixField === 'fontSize' ? CHECKUP_FONT_SIZE_MAX : CHECKUP_PAGE_PADDING_MAX)));
  }

  // 2. 行距
  if (settings.lineSpacing >= CHECKUP_LINE_SPACING_MIN
    && settings.lineSpacing <= CHECKUP_LINE_SPACING_MAX) {
    report.items.push(new CheckupIssue('line_spacing', '行距', `${round1(settings.lineSpacing)} 倍`,
      true, 'ok', '行距在 1.6~2.4 倍舒适区间', '', '', 0));
  } else {
    const tooTight: boolean = settings.lineSpacing < CHECKUP_LINE_SPACING_MIN;
    report.items.push(new CheckupIssue('line_spacing', '行距', `${round1(settings.lineSpacing)} 倍`,
      false, 'warn', tooTight ? '行距偏紧，中文字形容易糊在一起' : '行距偏松，行与行之间失去联系',
      '建议改为 1.9 倍（接近行高一半的段距）', 'lineSpacing', 1.9));
  }

  // 3. 段距
  if (settings.paragraphSpacing === -1
    || (settings.paragraphSpacing >= 0 && settings.paragraphSpacing <= 24)) {
    report.items.push(new CheckupIssue('paragraph_spacing', '段距',
      settings.paragraphSpacing < 0 ? '跟随行高' : `${settings.paragraphSpacing} vp`,
      true, 'ok', settings.paragraphSpacing < 0 ? '段距跟随行高一半，适合中文长文' : '段距适中',
      '', '', 0));
  } else {
    report.items.push(new CheckupIssue('paragraph_spacing', '段距', `${settings.paragraphSpacing} vp`,
      false, 'warn', '段距偏大，段落之间容易脱节',
      '建议改为跟随行高（-1）或 0~24vp', 'paragraphSpacing', -1));
  }

  // 4. 字间距
  if (settings.letterSpacing >= -0.5 && settings.letterSpacing <= 1.0) {
    report.items.push(new CheckupIssue('letter_spacing', '字间距', `${round1(settings.letterSpacing)} fp`,
      true, 'ok', '中文正文默认 0，未破坏词组连贯', '', '', 0));
  } else {
    report.items.push(new CheckupIssue('letter_spacing', '字间距', `${round1(settings.letterSpacing)} fp`,
      false, 'warn', '中文字间距过大/过小会破坏方块字节奏',
      '中文正文建议使用 0', 'letterSpacing', 0));
  }

  // 5. 页边距
  if (settings.pagePadding >= 12 && settings.pagePadding <= 48) {
    report.items.push(new CheckupIssue('page_padding', '左右页边距', `${Math.round(settings.pagePadding)} vp`,
      true, 'ok', '页边留白合适，单手握持不易挡住首字', '', '', 0));
  } else {
    report.items.push(new CheckupIssue('page_padding', '左右页边距', `${Math.round(settings.pagePadding)} vp`,
      false, 'warn', settings.pagePadding < 12 ? '页边过窄，单手容易挡住首字' : '页边过宽，屏幕利用率偏低',
      settings.pagePadding < 12 ? '建议至少 16vp' : '建议不超过 48vp',
      'pagePadding', settings.pagePadding < 12 ? 16 : 40));
  }

  // 6. 对比度（背景图无法直接算，给提示；护眼滤光会叠加一层滤色，单独说明）
  const eyeOn: boolean = settings.eyeOn === true;
  if (hasBackgroundImage) {
    report.items.push(new CheckupIssue('contrast', '背景对比度', '背景图',
      true, 'info', eyeOn
        ? '背景图与护眼滤光叠加会影响实际对比度，无法仅按纯色计算'
        : '背景图/透明遮罩会影响实际对比度，无法仅按纯色计算',
      '建议保持遮罩足够浅，或关闭背景图以获得最稳定的阅读对比度', '', 0));
  } else {
    const ratio: number = contrastRatio(palette.text, palette.background);
    report.contrast = ratio;
    const minRatio: number = palette.isDark ? 5 : 4.5;
    const tooHigh: boolean = palette.isDark && ratio > 15;
    if (ratio >= minRatio && !tooHigh) {
      report.items.push(new CheckupIssue('contrast', '文字对比度', `${ratio}:1`,
        true, 'ok', eyeOn
          ? '对比度符合可读性建议（护眼滤光会再压低一点亮度，实际观感略暗）'
          : '对比度符合可读性建议', '', '', 0));
    } else {
      report.items.push(new CheckupIssue('contrast', '文字对比度', `${ratio}:1`,
        false, 'warn', tooHigh ? '深色背景对比过强，夜间容易刺眼' : '文字与背景对比不足，长时间阅读易疲劳',
        eyeOn ? '建议换用内置纸色/夜间主题，或调低护眼强度' : '建议换用内置纸色/夜间主题，或调整自定义背景色',
        '', 0));
    }
  }

  // 7. 单手可达性（info 提示：不强制，但给出开启入口）
  if (settings.oneHand === true) {
    report.items.push(new CheckupIssue('one_hand', '单手可达性', '已开启',
      true, 'ok', '点屏幕任意处翻下一页，中间弹菜单，右滑回上一页', '', '', 0));
  } else {
    report.items.push(new CheckupIssue('one_hand', '单手可达性', '未开启',
      true, 'info', '单手握持时左右分区点击不易够到',
      '可在阅读页「更多 → 单手模式」开启：点任意处翻下一页，中间弹菜单',
      'oneHand', 1));
  }

  // 8. 字重
  const weight: number = Math.max(0, Math.min(2, Math.round(numOr(settings.textWeight, 0))));
  const weightLabel: string = weight === 2 ? '加粗' : (weight === 1 ? '中等' : '默认');
  if (weight === 2 && palette.isDark) {
    report.items.push(new CheckupIssue('text_weight', '字重', weightLabel,
      false, 'warn', '深色底上加粗容易糊字、笔画边缘发虚',
      '深色主题建议改为「中等」或「默认」', 'textWeight', 1));
  } else {
    report.items.push(new CheckupIssue('text_weight', '字重', weightLabel,
      true, 'ok', weight === 2 ? '浅色底上加粗能提升辨识度' : '字重与背景明暗匹配',
      '', '', 0));
  }

  // 9. 对齐
  const align: number = numOr(settings.textAlign, 0) === 1 ? 1 : 0;
  const alignLabel: string = align === 1 ? '两端对齐' : '默认左对齐';
  if (align === 1 && chars < 20) {
    report.items.push(new CheckupIssue('text_align', '文本对齐', alignLabel,
      false, 'warn', '每行字数偏少时两端对齐会明显拉大字间距',
      '窄屏或大字号下建议改为「默认左对齐」', 'textAlign', 0));
  } else {
    report.items.push(new CheckupIssue('text_align', '文本对齐', alignLabel,
      true, 'ok', align === 1 ? '每行字数充足，两端对齐不会明显拉字距' : '左对齐保持字距均匀',
      '', '', 0));
  }

  // 10. 休息提醒
  const restOn: boolean = settings.restReminderEnabled !== false;
  const restMinutes: number = Math.round(clampNum(
    numOr(settings.restReminderMinutes, CHECKUP_REST_MINUTES_SUGGEST),
    CHECKUP_REST_MINUTES_MIN, CHECKUP_REST_MINUTES_MAX));
  if (!restOn) {
    report.items.push(new CheckupIssue('rest_reminder', '休息提醒', '已关闭',
      true, 'info', '连续阅读不会提醒休息，容易一读就是很久',
      `建议开启并设为 ${CHECKUP_REST_MINUTES_SUGGEST} 分钟左右`, 'restReminderEnabled', 1));
  } else if (restMinutes > 60) {
    report.items.push(new CheckupIssue('rest_reminder', '休息提醒', `每 ${restMinutes} 分钟`,
      false, 'warn', '提醒间隔偏长，连续用眼容易过久',
      `建议缩短到 20~40 分钟（默认 ${CHECKUP_REST_MINUTES_SUGGEST} 分钟）`,
      'restReminderMinutes', CHECKUP_REST_MINUTES_SUGGEST));
  } else {
    report.items.push(new CheckupIssue('rest_reminder', '休息提醒', `每 ${restMinutes} 分钟`,
      true, 'ok', '休息提醒间隔合适', '', '', 0));
  }

  // 11. 护眼滤光（info 提示：夜间阅读可选）
  const eyeAutoNight: boolean = settings.eyeAutoNight === true;
  const eyeSchedule: boolean = settings.eyeSchedule === true;
  if (eyeOn || eyeAutoNight || eyeSchedule) {
    const mode: string = eyeOn ? '已开启' : (eyeAutoNight ? '跟随深色' : '已设定时');
    report.items.push(new CheckupIssue('eye_care', '护眼滤光', mode,
      true, 'ok', '已配置护眼滤光或夜间时段', '', '', 0));
  } else {
    report.items.push(new CheckupIssue('eye_care', '护眼滤光', '未开启',
      true, 'info', '夜间或暗光环境未开启护眼滤光',
      '夜间阅读可在阅读设置开启护眼滤光或限定时段（如 22:00~07:00）', '', 0));
  }

  // 12. 自动翻页间隔（info 提示：间隔过短来不及读完一页）
  const autoOn: boolean = settings.autoTurnOn === true;
  const autoSeconds: number = Math.round(clampNum(numOr(settings.autoTurnSeconds, 10), 1, 3600));
  if (!autoOn) {
    report.items.push(new CheckupIssue('auto_turn', '自动翻页', '未开启',
      true, 'ok', '按手动节奏阅读', '', '', 0));
  } else if (autoSeconds < CHECKUP_AUTO_TURN_SHORT_SECONDS) {
    report.items.push(new CheckupIssue('auto_turn', '自动翻页', `每 ${autoSeconds} 秒`,
      true, 'info', '自动翻页间隔过短，容易来不及读完一页',
      `建议调到 10 秒以上或关闭自动翻页`, '', 0));
  } else {
    report.items.push(new CheckupIssue('auto_turn', '自动翻页', `每 ${autoSeconds} 秒`,
      true, 'ok', '自动翻页间隔合适', '', '', 0));
  }

  for (let i = 0; i < report.items.length; i++) {
    const item: CheckupIssue = report.items[i];
    if (item.severity === 'info') {
      // 提示级不计入通过/建议调整，单独计数
      report.infoCount++;
    } else if (item.passed) {
      report.passedCount++;
    } else {
      report.warnCount++;
    }
  }
  return report;
}

function base64EncodeAscii(text: string): string {
  const chars: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
  let out: string = '';
  let i: number = 0;
  while (i < text.length) {
    const c1: number = text.charCodeAt(i++) & 0xFF;
    const has2: boolean = i < text.length;
    const c2: number = has2 ? (text.charCodeAt(i++) & 0xFF) : 0;
    const has3: boolean = i < text.length;
    const c3: number = has3 ? (text.charCodeAt(i++) & 0xFF) : 0;
    out += chars.charAt((c1 >> 2) & 63);
    out += chars.charAt(((c1 << 4) | (c2 >> 4)) & 63);
    out += has2 ? chars.charAt(((c2 << 2) | (c3 >> 6)) & 63) : '=';
    out += has3 ? chars.charAt(c3 & 63) : '=';
  }
  return out;
}

function base64DecodeAscii(text: string): string {
  const chars: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
  let clean: string = '';
  for (let i = 0; i < text.length; i++) {
    const ch: string = text.charAt(i);
    if (ch !== '=') {
      clean += ch;
    }
  }
  let out: string = '';
  let buffer: number = 0;
  let bits: number = 0;
  for (let i = 0; i < clean.length; i++) {
    const v: number = chars.indexOf(clean.charAt(i));
    if (v < 0) {
      return '';
    }
    buffer = (buffer << 6) | v;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out += String.fromCharCode((buffer >> bits) & 0xFF);
    }
  }
  return out;
}

export function encodePrescription(p: ReadingPrescription): string {
  const obj: Record<string, ESObject> = {
    'v': CHECKUP_PRESCRIPTION_VERSION,
    'fontSize': p.fontSize,
    'lineSpacing': p.lineSpacing,
    'paragraphSpacing': p.paragraphSpacing,
    'pagePadding': p.pagePadding,
    'letterSpacing': p.letterSpacing,
    'preset': p.preset,
    'textWeight': p.textWeight,
    'textAlign': p.textAlign,
    'oneHand': p.oneHand,
    'restReminderEnabled': p.restReminderEnabled,
    'restReminderMinutes': p.restReminderMinutes,
    'eyeOn': p.eyeOn,
    'eyeAutoNight': p.eyeAutoNight,
    'eyeSchedule': p.eyeSchedule
  };
  return CHECKUP_PRESCRIPTION_PREFIX_V2 + base64EncodeAscii(JSON.stringify(obj));
}

function boolOr(value: ESObject, def: boolean): boolean {
  return typeof value === 'boolean' ? (value as boolean) : def;
}

/**
 * 解码处方码：同时兼容 LD1-（v1）与 LD2-（v2）。
 * v1 只有 5 个版式数值 + preset；v2 追加阅读偏好字段，缺省按默认值补齐。
 * 数值字段越界不再整条判废，而是按合法区间夹取（夹取后仍可用）。
 */
export function decodePrescription(code: string): ReadingPrescription | null {
  if (code === null || code === undefined) {
    return null;
  }
  const text: string = code.trim();
  let prefixLen: number = 0;
  let expectVersion: number = 0;
  if (text.startsWith(CHECKUP_PRESCRIPTION_PREFIX_V2)) {
    prefixLen = CHECKUP_PRESCRIPTION_PREFIX_V2.length;
    expectVersion = 2;
  } else if (text.startsWith(CHECKUP_PRESCRIPTION_PREFIX)) {
    prefixLen = CHECKUP_PRESCRIPTION_PREFIX.length;
    expectVersion = 1;
  } else {
    return null;
  }
  const json: string = base64DecodeAscii(text.substring(prefixLen));
  if (json.length === 0) {
    return null;
  }
  let parsed: ESObject = null;
  try {
    parsed = JSON.parse(json) as ESObject;
  } catch (e) {
    return null;
  }
  if (parsed === null || parsed === undefined || typeof parsed !== 'object') {
    return null;
  }
  const obj: Record<string, ESObject> = parsed as Record<string, ESObject>;
  if (obj['v'] !== expectVersion) {
    return null;
  }
  const fontSize: ESObject = obj['fontSize'];
  const lineSpacing: ESObject = obj['lineSpacing'];
  const paragraphSpacing: ESObject = obj['paragraphSpacing'];
  const pagePadding: ESObject = obj['pagePadding'];
  const letterSpacing: ESObject = obj['letterSpacing'];
  if (typeof fontSize !== 'number' || typeof lineSpacing !== 'number'
    || typeof paragraphSpacing !== 'number' || typeof pagePadding !== 'number'
    || typeof letterSpacing !== 'number') {
    return null;
  }
  if (!Number.isFinite(fontSize as number) || !Number.isFinite(lineSpacing as number)
    || !Number.isFinite(paragraphSpacing as number) || !Number.isFinite(pagePadding as number)
    || !Number.isFinite(letterSpacing as number)) {
    return null;
  }
  const p = new ReadingPrescription();
  p.version = expectVersion;
  // 越界夹取而不是整条拒绝：分享的处方在别的设备/版本上也能落到合法区间
  p.fontSize = Math.round(clampNum(fontSize as number, CHECKUP_FONT_SIZE_MIN, CHECKUP_FONT_SIZE_MAX));
  p.lineSpacing = round1(clampNum(lineSpacing as number,
    CHECKUP_LINE_SPACING_LIMIT_MIN, CHECKUP_LINE_SPACING_LIMIT_MAX));
  p.paragraphSpacing = Math.round(clampNum(paragraphSpacing as number,
    CHECKUP_PARAGRAPH_MIN, CHECKUP_PARAGRAPH_MAX));
  p.pagePadding = Math.round(clampNum(pagePadding as number,
    CHECKUP_PAGE_PADDING_MIN, CHECKUP_PAGE_PADDING_MAX));
  p.letterSpacing = round1(clampNum(letterSpacing as number,
    CHECKUP_LETTER_SPACING_MIN, CHECKUP_LETTER_SPACING_MAX));
  const preset: ESObject = obj['preset'];
  p.preset = typeof preset === 'string' ? (preset as string) : 'standard';
  // v2 可选字段：缺省按默认值补齐，类型不对也回落到默认值
  const tw: ESObject = obj['textWeight'];
  p.textWeight = typeof tw === 'number' && Number.isFinite(tw as number)
    ? Math.max(0, Math.min(2, Math.round(tw as number))) : 0;
  const ta: ESObject = obj['textAlign'];
  p.textAlign = typeof ta === 'number' && (ta as number) === 1 ? 1 : 0;
  p.oneHand = boolOr(obj['oneHand'], false);
  p.restReminderEnabled = boolOr(obj['restReminderEnabled'], true);
  const rm: ESObject = obj['restReminderMinutes'];
  p.restReminderMinutes = typeof rm === 'number' && Number.isFinite(rm as number)
    ? Math.round(clampNum(rm as number, CHECKUP_REST_MINUTES_MIN, CHECKUP_REST_MINUTES_MAX))
    : CHECKUP_REST_MINUTES_SUGGEST;
  p.eyeOn = boolOr(obj['eyeOn'], false);
  p.eyeAutoNight = boolOr(obj['eyeAutoNight'], false);
  p.eyeSchedule = boolOr(obj['eyeSchedule'], false);
  return p;
}
