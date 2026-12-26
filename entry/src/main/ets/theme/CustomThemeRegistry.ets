/**
 * 自定义主题（对照上游 ui/config/SettingsCustomThemeScreen + SettingsThemeManageScreen）。
 *
 * 上游允许用户用「种子色」生成一整套 Material 3 配色并存成主题，可在主题管理里
 * 切换/删除/导入导出。本工程的做法：
 *   · 配色名约定 `CUSTOM#<seedHex6>`，例如 `CUSTOM#3F51B5`；
 *   · 由一个种子色按 HSL 派生 30+ 个角色色（primary / container / surface / outline …），
 *     亮暗两套分开算；
 *   · theme/ColorScheme.ets 的 forDark() 遇到 CUSTOM# 前缀就查本文件的注册表，
 *     所以「切主题」这条既有链路完全不用改。
 *
 * 派生规则（有意的简化，非完整 Material You 算法）：
 *   · primary = 种子色（暗色下略微提亮）
 *   · onPrimary = 按 primary 相对亮度选黑/白
 *   · *Container = 与表面色混合（亮色混合白、暗色混合黑）
 *   · secondary = 同色相、饱和度 ×0.55；tertiary = 色相 +60°、饱和度 ×0.8
 *   · 表面色 = 种子色相 + 低饱和度 + 高/低明度，保证「有主题感但不刺眼」
 *
 * 全部是纯函数，可在本机单测（对齐关系、确定性、明暗差异）。
 */
import { Md3ColorScheme } from './ThemeTokens';
import { SemanticColors } from './SemanticColors';

/** 自定义主题名前缀 */
export const CUSTOM_PREFIX: string = 'CUSTOM#';

/** 一个已保存的自定义主题 */
export class CustomThemeEntry {
  /** 唯一 id（= seedHex，避免重名冲突） */
  id: string = '';
  /** 展示名 */
  name: string = '';
  /** 种子色 0xRRGGBB */
  seed: number = 0;
  /** 创建时间（毫秒） */
  createdAt: number = 0;

  constructor(id: string = '', name: string = '', seed: number = 0, createdAt: number = 0) {
    this.id = id;
    this.name = name;
    this.seed = seed;
    this.createdAt = createdAt;
  }
}

/** 是否自定义配色名 */
export function isCustomSchemeName(name: string): boolean {
  return name.trim().toUpperCase().startsWith(CUSTOM_PREFIX);
}

/** 从配色名取种子色；非法返回 -1 */
export function seedOfSchemeName(name: string): number {
  const trimmed: string = name.trim();
  if (!isCustomSchemeName(trimmed)) {
    return -1;
  }
  const hex: string = trimmed.substring(CUSTOM_PREFIX.length).replace('#', '');
  if (hex.length !== 6) {
    return -1;
  }
  const value: number = parseInt(hex, 16);
  if (!Number.isFinite(value) || value < 0 || value > 0xFFFFFF) {
    return -1;
  }
  return value;
}

/** 种子色 → 配色名（统一大写 6 位） */
export function schemeNameOfSeed(seed: number): string {
  const clamped: number = Math.max(0, Math.min(Math.round(seed), 0xFFFFFF));
  let hex: string = clamped.toString(16).toUpperCase();
  while (hex.length < 6) {
    hex = '0' + hex;
  }
  return `${CUSTOM_PREFIX}${hex}`;
}

// ───────────────────────── 颜色工具 ─────────────────────────

/**
 * 0xAARRGGBB 或 0xRRGGBB → [r,g,b]。
 *
 * ⚠ 这里必须用 **掩码** 取低 24 位，不能「夹到 0xFFFFFF」：
 *   带 alpha 的颜色（如 0xFF1A1C1B）夹紧会变成纯白 0xFFFFFF，
 *   导致亮色主题的 onSurface 被当成白色 —— 对比度判断全错。
 */
export function rgbOf(color: number): number[] {
  const rounded: number = Math.round(color);
  const c: number = (rounded < 0 || rounded > 0xFFFFFF) ? (rounded & 0xFFFFFF) : rounded;
  return [(c >> 16) & 0xFF, (c >> 8) & 0xFF, c & 0xFF];
}

/** [r,g,b] → 0xRRGGBB（各分量夹到 0..255） */
export function colorOf(r: number, g: number, b: number): number {
  const rr: number = Math.max(0, Math.min(Math.round(r), 255));
  const gg: number = Math.max(0, Math.min(Math.round(g), 255));
  const bb: number = Math.max(0, Math.min(Math.round(b), 255));
  return (rr << 16) | (gg << 8) | bb;
}

/** 两色按比例混合（t=0 全 a，t=1 全 b） */
export function mixColor(a: number, b: number, t: number): number {
  const k: number = Math.max(0, Math.min(t, 1));
  const ca: number[] = rgbOf(a);
  const cb: number[] = rgbOf(b);
  return colorOf(ca[0] + (cb[0] - ca[0]) * k,
    ca[1] + (cb[1] - ca[1]) * k,
    ca[2] + (cb[2] - ca[2]) * k);
}

/** 相对亮度（0..1，sRGB 加权，用于选前景黑/白） */
export function luminanceOf(color: number): number {
  const c: number[] = rgbOf(color);
  const lin = (v: number): number => {
    const s: number = v / 255;
    return s <= 0.03928 ? s / 12.92 : Math.pow((s + 0.055) / 1.055, 2.4);
  };
  return 0.2126 * lin(c[0]) + 0.7152 * lin(c[1]) + 0.0722 * lin(c[2]);
}

/** 该色上应该用黑字还是白字（统一走 SemanticColors.onColor） */
export function foregroundOn(color: number): number {
  return SemanticColors.onColor(color);
}

/** RGB → HSL（h:0..360, s:0..1, l:0..1） */
export function hslOf(color: number): number[] {
  const c: number[] = rgbOf(color);
  const r: number = c[0] / 255;
  const g: number = c[1] / 255;
  const b: number = c[2] / 255;
  const max: number = Math.max(r, g, b);
  const min: number = Math.min(r, g, b);
  const l: number = (max + min) / 2;
  const d: number = max - min;
  if (d === 0) {
    return [0, 0, l];
  }
  const s: number = l > 0.5 ? d / (2 - max - min) : d / (max + min);
  let h: number = 0;
  if (max === r) {
    h = ((g - b) / d) % 6;
  } else if (max === g) {
    h = (b - r) / d + 2;
  } else {
    h = (r - g) / d + 4;
  }
  h = h * 60;
  if (h < 0) {
    h += 360;
  }
  return [h, s, l];
}

/** HSL → RGB */
export function colorOfHsl(h: number, s: number, l: number): number {
  const hh: number = ((h % 360) + 360) % 360;
  const ss: number = Math.max(0, Math.min(s, 1));
  const ll: number = Math.max(0, Math.min(l, 1));
  const c: number = (1 - Math.abs(2 * ll - 1)) * ss;
  const x: number = c * (1 - Math.abs(((hh / 60) % 2) - 1));
  const m: number = ll - c / 2;
  let rr: number = 0;
  let gg: number = 0;
  let bb: number = 0;
  if (hh < 60) {
    rr = c; gg = x; bb = 0;
  } else if (hh < 120) {
    rr = x; gg = c; bb = 0;
  } else if (hh < 180) {
    rr = 0; gg = c; bb = x;
  } else if (hh < 240) {
    rr = 0; gg = x; bb = c;
  } else if (hh < 300) {
    rr = x; gg = 0; bb = c;
  } else {
    rr = c; gg = 0; bb = x;
  }
  return colorOf((rr + m) * 255, (gg + m) * 255, (bb + m) * 255);
}

// ───────────────────────── 配色派生 ─────────────────────────

/**
 * 由种子色派生整套配色。
 * @param seed 0xRRGGBB
 * @param dark 是否暗色
 */
export function buildCustomScheme(seed: number, dark: boolean): Md3ColorScheme {
  const hsl: number[] = hslOf(seed);
  const h: number = hsl[0];
  const s: number = hsl[1];

  // 亮色：以白为底；暗色：以深黑为底（保留一点点色相）
  const baseBg: number = dark ? colorOfHsl(h, Math.min(s * 0.30, 0.22), 0.07)
    : colorOfHsl(h, Math.min(s * 0.20, 0.18), 0.985);
  const surfaceTint: number = dark ? 0x000000 : 0xFFFFFF;

  const primary: number = dark ? colorOfHsl(h, Math.max(s, 0.45), 0.80)
    : colorOfHsl(h, Math.max(s, 0.50), 0.42);
  const onPrimary: number = foregroundOn(primary);
  const primaryContainer: number = dark ? colorOfHsl(h, Math.min(s, 0.55), 0.24)
    : colorOfHsl(h, Math.min(Math.max(s, 0.35), 0.85), 0.88);
  const onPrimaryContainer: number = dark ? colorOfHsl(h, Math.min(s, 0.6), 0.92)
    : colorOfHsl(h, Math.min(s, 0.7), 0.20);

  const secondary: number = dark ? colorOfHsl(h, Math.min(s * 0.55, 0.55), 0.72)
    : colorOfHsl(h, Math.min(s * 0.55, 0.45), 0.40);
  const onSecondary: number = foregroundOn(secondary);
  const secondaryContainer: number = dark ? colorOfHsl(h, Math.min(s * 0.5, 0.45), 0.22)
    : colorOfHsl(h, Math.min(s * 0.5, 0.55), 0.90);
  const onSecondaryContainer: number = dark ? colorOfHsl(h, Math.min(s * 0.6, 0.5), 0.90)
    : colorOfHsl(h, Math.min(s * 0.6, 0.6), 0.18);

  const tertiaryHue: number = h + 60;
  const tertiary: number = dark ? colorOfHsl(tertiaryHue, Math.min(s * 0.8, 0.6), 0.74)
    : colorOfHsl(tertiaryHue, Math.min(s * 0.8, 0.55), 0.42);
  const onTertiary: number = foregroundOn(tertiary);
  const tertiaryContainer: number = dark ? colorOfHsl(tertiaryHue, Math.min(s * 0.7, 0.5), 0.23)
    : colorOfHsl(tertiaryHue, Math.min(s * 0.7, 0.6), 0.89);
  const onTertiaryContainer: number = dark ? colorOfHsl(tertiaryHue, Math.min(s * 0.7, 0.55), 0.91)
    : colorOfHsl(tertiaryHue, Math.min(s * 0.7, 0.65), 0.19);

  // error 固定色（Material 红），保证任何主题下「危险」语义一致
  const error: number = dark ? 0xFFFFB4AB : 0xFFBA1A1A;
  const onError: number = dark ? 0xFF690005 : 0xFFFFFFFF;
  const errorContainer: number = dark ? 0xFF93000A : 0xFFFFDAD6;
  const onErrorContainer: number = dark ? 0xFFFFDAD6 : 0xFF410002;

  const background: number = baseBg;
  const onBackground: number = dark ? 0xFFE2E3E1 : 0xFF1A1C1B;
  const surface: number = baseBg;
  const onSurface: number = onBackground;
  const surfaceVariantColor: number = dark ? colorOfHsl(h, Math.min(s * 0.25, 0.18), 0.20)
    : colorOfHsl(h, Math.min(s * 0.20, 0.16), 0.92);
  const onSurfaceVariant: number = dark ? colorOfHsl(h, Math.min(s * 0.25, 0.20), 0.78)
    : colorOfHsl(h, Math.min(s * 0.25, 0.20), 0.32);
  const outline: number = dark ? colorOfHsl(h, Math.min(s * 0.2, 0.16), 0.60)
    : colorOfHsl(h, Math.min(s * 0.2, 0.16), 0.50);
  const outlineVariantColor: number = dark ? colorOfHsl(h, Math.min(s * 0.2, 0.14), 0.32)
    : colorOfHsl(h, Math.min(s * 0.2, 0.14), 0.78);
  const scrim: number = 0xFF000000;
  const inverseSurface: number = dark ? 0xFFE2E3E1 : 0xFF2F3130;
  const inverseOnSurface: number = dark ? 0xFF2F3130 : 0xFFEFF1EF;
  const inversePrimary: number = dark ? colorOfHsl(h, Math.max(s, 0.5), 0.42)
    : colorOfHsl(h, Math.max(s, 0.5), 0.80);

  const out: Md3ColorScheme = new Md3ColorScheme();
  out.primary = primary;
  out.onPrimary = onPrimary;
  out.primaryContainer = primaryContainer;
  out.onPrimaryContainer = onPrimaryContainer;
  out.secondary = secondary;
  out.onSecondary = onSecondary;
  out.secondaryContainer = secondaryContainer;
  out.onSecondaryContainer = onSecondaryContainer;
  out.tertiary = tertiary;
  out.onTertiary = onTertiary;
  out.tertiaryContainer = tertiaryContainer;
  out.onTertiaryContainer = onTertiaryContainer;
  out.error = error;
  out.onError = onError;
  out.errorContainer = errorContainer;
  out.onErrorContainer = onErrorContainer;
  out.background = background;
  out.onBackground = onBackground;
  out.surface = surface;
  out.onSurface = onSurface;
  out.surfaceVariant = surfaceVariantColor;
  out.onSurfaceVariant = onSurfaceVariant;
  out.outline = outline;
  out.outlineVariant = outlineVariantColor;
  out.scrim = scrim;
  out.inverseSurface = inverseSurface;
  out.inverseOnSurface = inverseOnSurface;
  out.inversePrimary = inversePrimary;
  // surfaceContainer 系列：给卡片/弹窗用，按表面色 + 分层亮度
  const step: number = dark ? 0.045 : 0.022;
  out.surfaceContainerLowest = mixColor(surface, surfaceTint, dark ? -0.0 : 0.06);
  out.surfaceContainerLow = mixColor(surface, surfaceTint, dark ? 0.05 : 0.03);
  out.surfaceContainer = mixColor(surface, surfaceTint, dark ? 0.09 : 0.05);
  out.surfaceContainerHigh = mixColor(surface, surfaceTint, dark ? 0.13 : 0.07);
  out.surfaceContainerHighest = mixColor(surface, surfaceTint, dark ? 0.17 : 0.09);
  out.primaryFixed = primaryContainer;
  out.onPrimaryFixed = onPrimaryContainer;
  out.primaryFixedDim = mixColor(primary, surface, dark ? 0.55 : 0.25);
  out.onPrimaryFixedVariant = onPrimaryContainer;
  // fixed 系列的另外两族（chip / 徽章会用到），与 primary 同规则
  out.secondaryFixed = secondaryContainer;
  out.onSecondaryFixed = onSecondaryContainer;
  out.secondaryFixedDim = mixColor(secondary, surface, dark ? 0.55 : 0.25);
  out.onSecondaryFixedVariant = onSecondaryContainer;
  out.tertiaryFixed = tertiaryContainer;
  out.onTertiaryFixed = onTertiaryContainer;
  out.tertiaryFixedDim = mixColor(tertiary, surface, dark ? 0.55 : 0.25);
  out.onTertiaryFixedVariant = onTertiaryContainer;
  // 表面明暗两端（暗色下的「更暗」/亮色下的「更亮」）
  out.surfaceDim = dark ? mixColor(surface, 0x000000, 0.10) : mixColor(surface, 0x000000, 0.12);
  out.surfaceBright = dark ? mixColor(surface, 0xFFFFFF, 0.12) : mixColor(surface, 0xFFFFFF, 0.06);
  void step;
  return out;
}

// ───────────────────────── 注册表 ─────────────────────────

/** 已生成配色的缓存：key = `${dark}|${seed}` */
const schemeCache: Map<string, Md3ColorScheme> = new Map<string, Md3ColorScheme>();
const MAX_CACHE: number = 64;

/**
 * 按配色名取自定义配色；不是 CUSTOM# 或解析失败返回 null。
 * theme/ColorScheme.ets 的 forDark() 会先问这里。
 */
export function customSchemeOfName(name: string, dark: boolean): Md3ColorScheme | null {
  const seed: number = seedOfSchemeName(name);
  if (seed < 0) {
    return null;
  }
  return customSchemeOfSeed(seed, dark);
}

/** 按种子色取（带缓存） */
export function customSchemeOfSeed(seed: number, dark: boolean): Md3ColorScheme {
  const key: string = `${dark ? 'D' : 'L'}|${seed}`;
  const cached: Md3ColorScheme | undefined = schemeCache.get(key);
  if (cached !== undefined) {
    return cached;
  }
  const built: Md3ColorScheme = buildCustomScheme(seed, dark);
  if (schemeCache.size >= MAX_CACHE) {
    const first: string | undefined = schemeCache.keys().next().value;
    if (first !== undefined) {
      schemeCache.delete(first);
    }
  }
  schemeCache.set(key, built);
  return built;
}

/** 清缓存（改派生规则后调试用） */
export function clearCustomSchemeCache(): void {
  schemeCache.clear();
}

// ───────────────────────── 序列化（保存列表用） ─────────────────────────

/** 列表 → JSON（只存 id/name/seed/createdAt） */
export function encodeEntries(entries: CustomThemeEntry[]): string {
  const parts: string[] = [];
  for (let i = 0; i < entries.length; i++) {
    const e: CustomThemeEntry = entries[i];
    const item: Record<string, ESObject> = {
      'id': e.id, 'name': e.name, 'seed': e.seed, 'createdAt': e.createdAt
    };
    parts.push(JSON.stringify(item));
  }
  return `[${parts.join(',')}]`;
}

/** JSON → 列表（坏条目跳过；seed 非法也跳过） */
export function decodeEntries(text: string): CustomThemeEntry[] {
  const out: CustomThemeEntry[] = [];
  if (text.length === 0) {
    return out;
  }
  let arr: Record<string, ESObject>[];
  try {
    arr = JSON.parse(text) as Record<string, ESObject>[];
  } catch (e) {
    return out;
  }
  if (!Array.isArray(arr)) {
    return out;
  }
  for (let i = 0; i < arr.length; i++) {
    const item: Record<string, ESObject> = arr[i];
    const seedValue: ESObject = item.seed;
    if (typeof seedValue !== 'number') {
      continue;
    }
    const seed: number = seedValue as number;
    if (seed < 0 || seed > 0xFFFFFF) {
      continue;
    }
    const idValue: ESObject = item.id;
    const nameValue: ESObject = item.name;
    const createdValue: ESObject = item.createdAt;
    const id: string = typeof idValue === 'string' && (idValue as string).length > 0
      ? idValue as string : schemeNameOfSeed(seed);
    const name: string = typeof nameValue === 'string' && (nameValue as string).length > 0
      ? nameValue as string : `自定义 ${schemeNameOfSeed(seed).substring(CUSTOM_PREFIX.length)}`;
    const createdAt: number = typeof createdValue === 'number' ? createdValue as number : 0;
    out.push(new CustomThemeEntry(id, name, seed, createdAt));
  }
  return out;
}

/** 新增或替换（按 id 去重），返回新数组 */
export function upsertEntry(entries: CustomThemeEntry[], entry: CustomThemeEntry): CustomThemeEntry[] {
  const out: CustomThemeEntry[] = [];
  let replaced: boolean = false;
  for (let i = 0; i < entries.length; i++) {
    if (entries[i].id === entry.id) {
      out.push(entry);
      replaced = true;
    } else {
      out.push(entries[i]);
    }
  }
  if (!replaced) {
    out.push(entry);
  }
  return out;
}

/** 删除一项，返回新数组 */
export function removeEntry(entries: CustomThemeEntry[], id: string): CustomThemeEntry[] {
  const out: CustomThemeEntry[] = [];
  for (let i = 0; i < entries.length; i++) {
    if (entries[i].id !== id) {
      out.push(entries[i]);
    }
  }
  return out;
}
