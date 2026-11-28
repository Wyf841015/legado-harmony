/**
 * 护眼模式（整屏滤光）。
 *
 * 上游：ui/book/read/EyeProtection.kt（GPL-3.0，legado）
 *   · intensity 0..100 → 色温 5500K..2596K，再按色温算 RGB 乘子做整页 colorFilter
 *   · 生效判定：手动开关 **或** 「跟随深色模式」；可选时段（支持跨零点 22:00–07:00）
 *
 * 本工程差异：
 *   · ArkTS 没有 Compose 那种 `colorFilter` modifier，所以渲染侧用**叠加层**近似：
 *     同一套色温 → 叠加色（暖色）+ alpha（强度）盖在正文上
 *   · 算法（色温公式、时段跨零点、解析容错）保持与上游同口径，全部放在这里做纯函数，
 *     让 Node 能断言 —— 时段边界和"跨零点"是最容易写错的。
 *
 * 注意：本文件只决定「什么颜色、多透明、此刻该不该生效」，不碰 UI。
 */

/** 强度范围 */
export const EYE_MIN_INTENSITY: number = 0;
export const EYE_MAX_INTENSITY: number = 100;
export const EYE_DEFAULT_INTENSITY: number = 40;

/** 色温区间（与上游一致） */
const MIN_FILTER_TEMPERATURE: number = 2596;
const MAX_FILTER_TEMPERATURE: number = 5500;

/** 上游的二次拟合系数 */
const COEFF_R2: number = 0;
const COEFF_R1: number = 0;
const COEFF_R0: number = 1;
const COEFF_G2: number = -9.623533e-9;
const COEFF_G1: number = 1.5304548e-4;
const COEFF_G0: number = 0.39078277;
const COEFF_B2: number = -1.8935904e-8;
const COEFF_B1: number = 3.024122e-4;
const COEFF_B0: number = -0.1986509;

/** 强度夹取 */
export function clampIntensity(intensity: number): number {
  if (!Number.isFinite(intensity)) {
    return EYE_DEFAULT_INTENSITY;
  }
  const v: number = Math.round(intensity);
  if (v < EYE_MIN_INTENSITY) {
    return EYE_MIN_INTENSITY;
  }
  if (v > EYE_MAX_INTENSITY) {
    return EYE_MAX_INTENSITY;
  }
  return v;
}

/** 强度 → 色温（0 强度 = 5500K 不偏色；100 强度 = 2596K 最暖） */
export function temperatureForIntensity(intensity: number): number {
  const i: number = clampIntensity(intensity);
  const span: number = MAX_FILTER_TEMPERATURE - MIN_FILTER_TEMPERATURE;
  return Math.round(MAX_FILTER_TEMPERATURE - (span * i) / EYE_MAX_INTENSITY);
}

/** 一个颜色 */
export class EyeFilterColor {
  red: number = 255;
  green: number = 255;
  blue: number = 255;
  /** 0..1 叠加透明度 */
  alpha: number = 0;

  constructor(red: number = 255, green: number = 255, blue: number = 255, alpha: number = 0) {
    this.red = red;
    this.green = green;
    this.blue = blue;
    this.alpha = alpha;
  }

  /** 组装成 ARGB 整数（ArkUI 的 backgroundColor 直接吃） */
  toArgb(): number {
    const a: number = Math.round(this.alpha * 255);
    return ((a & 0xff) << 24) | ((this.red & 0xff) << 16)
      | ((this.green & 0xff) << 8) | (this.blue & 0xff);
  }
}

/**
 * 强度 → 叠加色。
 *
 * 思路：按上游公式算出色温对应的 R/G/B 乘子（0..1 以上都有），
 * 蓝光越少 → 叠加层越偏暖。叠加层用「乘子越小、补得越多」的方式换算成不透明度，
 * 这样强度 0 时 alpha 也是 0（完全不可见），不会给正常阅读上一层灰。
 */
export function filterColorForIntensity(intensity: number): EyeFilterColor {
  const i: number = clampIntensity(intensity);
  if (i <= EYE_MIN_INTENSITY) {
    return new EyeFilterColor(255, 255, 255, 0);
  }
  const cct: number = temperatureForIntensity(i);
  const sq: number = cct * cct;
  const red: number = sq * COEFF_R2 + cct * COEFF_R1 + COEFF_R0;
  const green: number = sq * COEFF_G2 + cct * COEFF_G1 + COEFF_G0;
  const blue: number = sq * COEFF_B2 + cct * COEFF_B1 + COEFF_B0;
  // 蓝通道被压得最狠 —— 它的缺口就是该补的暖色量
  const blueLoss: number = Math.max(0, 1 - Math.min(1, blue));
  // 强度本身给一个基线，避免弱强度时肉眼完全看不出（但强度 0 仍然要精确为 0）
  const base: number = i / EYE_MAX_INTENSITY;
  const alpha: number = Math.min(0.55, base * 0.35 + blueLoss * 0.5);
  // 叠加色：红绿满、蓝按缺口扣（越暖越偏琥珀）
  const outBlue: number = Math.round(255 * Math.min(1, Math.max(0.55, blue + 0.25)));
  const outGreen: number = Math.round(255 * Math.min(1, Math.max(0.82, green)));
  const outRed: number = Math.round(255 * Math.min(1, Math.max(0.95, red)));
  return new EyeFilterColor(outRed, outGreen, outBlue, alpha);
}

/* ══════════════════════════ 时段 ══════════════════════════ */

/**
 * "22:00" / "7:05" / "07：05"（全角冒号也认）→ 当天分钟数；解析失败返回 -1。
 * 与上游 parseTime 一样：把非 ASCII 数字归一化后再解析，失败不抛。
 */
export function parseTimeToMinutes(value: string): number {
  if (value === null || value === undefined) {
    return -1;
  }
  const trimmed: string = value.trim();
  if (trimmed.length === 0) {
    return -1;
  }
  // 全角数字/全角冒号归一
  let normalized: string = '';
  for (let i = 0; i < trimmed.length; i++) {
    const code: number = trimmed.charCodeAt(i);
    if (code >= 0xFF10 && code <= 0xFF19) {
      // ０-９
      normalized += String.fromCharCode(code - 0xFF10 + 48);
    } else if (code === 0xFF1A) {
      // 全角冒号
      normalized += ':';
    } else {
      normalized += trimmed.charAt(i);
    }
  }
  const sep: number = normalized.indexOf(':');
  if (sep <= 0 || sep >= normalized.length - 1) {
    return -1;
  }
  const hh: string = normalized.substring(0, sep);
  const mm: string = normalized.substring(sep + 1);
  if (!isAllDigits(hh) || !isAllDigits(mm)) {
    return -1;
  }
  const h: number = parseInt(hh, 10);
  const m: number = parseInt(mm, 10);
  if (!Number.isFinite(h) || !Number.isFinite(m)) {
    return -1;
  }
  if (h < 0 || h > 23 || m < 0 || m > 59) {
    return -1;
  }
  return h * 60 + m;
}

function isAllDigits(text: string): boolean {
  if (text.length === 0) {
    return false;
  }
  for (let i = 0; i < text.length; i++) {
    const code: number = text.charCodeAt(i);
    if (code < 48 || code > 57) {
      return false;
    }
  }
  return true;
}

/** 分钟数 → "HH:mm"（面板回显用） */
export function minutesToTime(minutes: number): string {
  if (!Number.isFinite(minutes)) {
    return '00:00';
  }
  let v: number = Math.round(minutes) % (24 * 60);
  if (v < 0) {
    v += 24 * 60;
  }
  const h: number = Math.floor(v / 60);
  const m: number = v % 60;
  return `${h < 10 ? '0' : ''}${h}:${m < 10 ? '0' : ''}${m}`;
}

/**
 * 此刻是否落在 [start, end) 内（**支持跨零点**，如 22:00–07:00）。
 *
 * 边界口径照上游：start == end 视为全天生效；时间解析失败视为「不看时段」。
 */
export function isWithinSchedule(startTime: string, endTime: string, nowMinutes: number): boolean {
  const start: number = parseTimeToMinutes(startTime);
  const end: number = parseTimeToMinutes(endTime);
  if (start < 0 || end < 0) {
    return true;
  }
  if (start === end) {
    return true;
  }
  const now: number = Number.isFinite(nowMinutes) ? nowMinutes : 0;
  if (start < end) {
    return now >= start && now < end;
  }
  // 跨零点
  return now >= start || now < end;
}

/**
 * 护眼此刻是否生效。
 *
 * @param enabled 手动开关
 * @param autoNight 「跟随深色模式」：深色时自动开
 * @param isDark 当前是否深色
 * @param schedule 是否启用时段限制
 * @param startTime / endTime "HH:mm"
 * @param nowMinutes 当前分钟数（0..1439）
 */
export function isEyeProtectionActive(enabled: boolean, autoNight: boolean, isDark: boolean,
  schedule: boolean, startTime: string, endTime: string, nowMinutes: number): boolean {
  if (!enabled && !(autoNight && isDark)) {
    return false;
  }
  if (!schedule) {
    return true;
  }
  return isWithinSchedule(startTime, endTime, nowMinutes);
}

/** 当前时间 → 当天分钟数（页面用；抽出来是为了**页面里不再自己算**） */
export function nowMinutesOf(now: Date): number {
  return now.getHours() * 60 + now.getMinutes();
}
