/**
 * 阅读体检：版式建议与阅读处方（纯逻辑，无 UI/平台依赖）。
 *
 * 处方格式约定（LD1-）：
 *   LD1-<base64url(JSON)>，JSON 只含版式参数，不含书籍/正文/账号。
 *   例：{"v":1,"fontSize":22,"lineSpacing":1.9,"paragraphSpacing":-1,
 *        "pagePadding":20,"letterSpacing":0,"preset":"standard"}
 */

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

/** 体检读取的设置子集（由页面显式构造，ArkTS 不支持结构化类型隐式转换） */
export class CheckupSettings {
  fontSize: number = 22;
  lineSpacing: number = 1.9;
  paragraphSpacing: number = -1;
  letterSpacing: number = 0;
  pagePadding: number = 20;
  backgroundImageUri: string = '';

  constructor(fontSize: number = 22, lineSpacing: number = 1.9,
    paragraphSpacing: number = -1, letterSpacing: number = 0,
    pagePadding: number = 20, backgroundImageUri: string = '') {
    this.fontSize = fontSize;
    this.lineSpacing = lineSpacing;
    this.paragraphSpacing = paragraphSpacing;
    this.letterSpacing = letterSpacing;
    this.pagePadding = pagePadding;
    this.backgroundImageUri = backgroundImageUri;
  }
}

export class CheckupPalette {
  background: number = 0xFFFFFFFF;
  text: number = 0xFF000000;
  isDark: boolean = false;

  constructor(background: number = 0xFFFFFFFF, text: number = 0xFF000000, isDark: boolean = false) {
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

  constructor(src?: ReadingPrescription) {
    if (src !== undefined) {
      this.fontSize = src.fontSize;
      this.lineSpacing = src.lineSpacing;
      this.paragraphSpacing = src.paragraphSpacing;
      this.pagePadding = src.pagePadding;
      this.letterSpacing = src.letterSpacing;
      this.preset = src.preset;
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

/** 估算每行中文字数：可用宽度 ÷ (字号 + 字间距) */
export function estimateCharsPerLine(settings: CheckupSettings, screenWidthVp: number): number {
  const usable: number = Math.max(0, screenWidthVp - settings.pagePadding * 2);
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

/** 体检清单：每项都给出是否通过 + 可选的一键修复值 */
export function evaluateCheckup(settings: CheckupSettings, screenWidthVp: number,
  palette: CheckupPalette, hasBackgroundImage: boolean = false): CheckupReport {
  const report = new CheckupReport();
  const chars: number = estimateCharsPerLine(settings, screenWidthVp);
  report.charsPerLine = chars;

  // 1. 每行字数
  if (chars >= CHECKUP_TARGET_CHARS_MIN && chars <= CHECKUP_TARGET_CHARS_MAX) {
    report.items.push(new CheckupIssue('line_length', '每行字数', `${chars} 字`,
      true, 'ok', `处于中文长文舒适区间（${CHECKUP_TARGET_CHARS_MIN}~${CHECKUP_TARGET_CHARS_MAX} 字）`, '', '', 0));
  } else if (chars < CHECKUP_TARGET_CHARS_MIN) {
    const cw: number = Math.max(1, settings.fontSize + settings.letterSpacing);
    const maxPadForMin: number = Math.floor((screenWidthVp - CHECKUP_TARGET_CHARS_MIN * cw) / 2);
    let fixField: string = 'pagePadding';
    let fixValue: number = settings.pagePadding;
    if (maxPadForMin >= CHECKUP_PAGE_PADDING_MIN && settings.pagePadding > maxPadForMin) {
      // 减少边距就能让每行达到下限（直接给到刚好达标的最小改动，避免反复点“采用建议”）
      fixField = 'pagePadding';
      fixValue = clampNum(maxPadForMin, CHECKUP_PAGE_PADDING_MIN, CHECKUP_PAGE_PADDING_MAX);
    } else {
      // 边距已到下限仍不够：按当前边距计算能达标的最大字号；不能只减 2（可能永远到不了）
      const maxFont: number = Math.floor((screenWidthVp - settings.pagePadding * 2)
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
      && Math.floor(Math.max(0, screenWidthVp - pad * 2) / cw) > CHECKUP_TARGET_CHARS_MAX) {
      pad += 1;
    }
    if (Math.floor(Math.max(0, screenWidthVp - pad * 2) / cw) <= CHECKUP_TARGET_CHARS_MAX) {
      fixField = 'pagePadding';
      fixValue = pad;
    } else {
      let fs: number = settings.fontSize;
      while (fs < CHECKUP_FONT_SIZE_MAX
        && Math.floor(Math.max(0, screenWidthVp - settings.pagePadding * 2)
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
    report.items.push(new CheckupIssue('page_padding', '左右页边<|place_holder_mm_span_0442|>', `${Math.round(settings.pagePadding)} vp`,
      true, 'ok', '页边留白合适，单手握持不易挡住首字', '', '', 0));
  } else {
    report.items.push(new CheckupIssue('page_padding', '左右页边距', `${Math.round(settings.pagePadding)} vp`,
      false, 'warn', settings.pagePadding < 12 ? '页边过窄，单手容易挡住首字' : '页边过宽，屏幕利用率偏低',
      settings.pagePadding < 12 ? '建议至少 16vp' : '建议不超过 48vp',
      'pagePadding', settings.pagePadding < 12 ? 16 : 40));
  }

  // 6. 对比度（背景图无法直接算，给提示）
  if (hasBackgroundImage) {
    report.items.push(new CheckupIssue('contrast', '背景对比度', '背景图',
      true, 'info', '背景图/透明遮罩会影响实际对比度，无法仅按纯色计算',
      '建议保持遮罩足够浅，或关闭背景图以获得最稳定的阅读对比度', '', 0));
  } else {
    const ratio: number = contrastRatio(palette.text, palette.background);
    report.contrast = ratio;
    const minRatio: number = palette.isDark ? 5 : 4.5;
    const tooHigh: boolean = palette.isDark && ratio > 15;
    if (ratio >= minRatio && !tooHigh) {
      report.items.push(new CheckupIssue('contrast', '文字对比度', `${ratio}:1`,
        true, 'ok', '对比度符合可读性建议', '', '', 0));
    } else {
      report.items.push(new CheckupIssue('contrast', '文字对比度', `${ratio}:1`,
        false, 'warn', tooHigh ? '深色背景对比过强，夜间容易刺眼' : '文字与背景对比不足，长时间阅读易疲劳',
        '建议换用内置纸色/夜间主题，或调整自定义背景色', '', 0));
    }
  }

  for (let i = 0; i < report.items.length; i++) {
    if (report.items[i].passed) {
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
    'v': 1,
    'fontSize': p.fontSize,
    'lineSpacing': p.lineSpacing,
    'paragraphSpacing': p.paragraphSpacing,
    'pagePadding': p.pagePadding,
    'letterSpacing': p.letterSpacing,
    'preset': p.preset
  };
  return CHECKUP_PRESCRIPTION_PREFIX + base64EncodeAscii(JSON.stringify(obj));
}

export function decodePrescription(code: string): ReadingPrescription | null {
  if (code === null || code === undefined) {
    return null;
  }
  const text: string = code.trim();
  if (!text.startsWith(CHECKUP_PRESCRIPTION_PREFIX)) {
    return null;
  }
  const json: string = base64DecodeAscii(text.substring(CHECKUP_PRESCRIPTION_PREFIX.length));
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
  if (obj['v'] !== 1) {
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
  const fs: number = fontSize as number;
  const ls: number = lineSpacing as number;
  const ps: number = paragraphSpacing as number;
  const pp: number = pagePadding as number;
  const letter = letterSpacing as number;
  if (fs < CHECKUP_FONT_SIZE_MIN || fs > CHECKUP_FONT_SIZE_MAX
    || ls < CHECKUP_LINE_SPACING_LIMIT_MIN || ls > CHECKUP_LINE_SPACING_LIMIT_MAX
    || ps < CHECKUP_PARAGRAPH_MIN || ps > CHECKUP_PARAGRAPH_MAX
    || pp < CHECKUP_PAGE_PADDING_MIN || pp > CHECKUP_PAGE_PADDING_MAX
    || letter < CHECKUP_LETTER_SPACING_MIN || letter > CHECKUP_LETTER_SPACING_MAX) {
    return null;
  }
  const p = new ReadingPrescription();
  p.fontSize = Math.round(fs);
  p.lineSpacing = round1(ls);
  p.paragraphSpacing = Math.round(ps);
  p.pagePadding = Math.round(pp);
  p.letterSpacing = round1(letter);
  const preset: ESObject = obj['preset'];
  p.preset = typeof preset === 'string' ? (preset as string) : 'standard';
  return p;
}
