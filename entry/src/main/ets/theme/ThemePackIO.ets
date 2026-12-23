/**
 * 主题包导出/导入（纯逻辑，无平台依赖）。
 *
 * 导出格式：
 *   { "format": "legado-harmony-theme-pack", "version": 1, "exportedAt": ms,
 *     "themes": [{ "name": "...", "seed": "#RRGGBB", "createdAt": ms }] }
 *
 * 导入兼容：
 *   · 本工程主题包（themes 数组）
 *   · 普通 JSON 数组 [{"name": "...", "seed": "#RRGGBB"}]
 *   · 单个主题对象 / 上游导出 [{themeName, primaryColor: "#RRGGBB"}]
 * 只取自定义主题需要的种子色与名称；坏条目跳过并计数。
 */
import { CustomThemeEntry, schemeNameOfSeed } from './CustomThemeRegistry';
import { JsonUtils } from '../utils/JsonUtils';

export const THEME_PACK_FORMAT: string = 'legado-harmony-theme-pack';
export const THEME_PACK_VERSION: number = 1;

const SEED_KEYS: string[] = [
  'seed', 'seedColor', 'primaryColor', 'themeColor', 'cPrimary', 'primary',
  'themeColorPrimary', 'colorPrimary', 'primaryColorHex', 'color'
];

export class ThemePackParseResult {
  ok: boolean = false;
  entries: CustomThemeEntry[] = [];
  skipped: number = 0;
  error: string = '';
}

function toHex6(seed: number): string {
  let hex: string = Math.max(0, Math.min(Math.round(seed), 0xFFFFFF)).toString(16).toUpperCase();
  while (hex.length < 6) {
    hex = '0' + hex;
  }
  return '#' + hex;
}

/** 解析颜色：支持 #RRGGBB / #AARRGGBB / 0xRRGGBB / 纯数字 / CUSTOM# 前缀；失败 -1 */
export function themeSeedFromValue(value: ESObject): number {
  if (value === undefined || value === null) {
    return -1;
  }
  if (typeof value === 'number') {
    const n: number = Math.round(value as number);
    if (!Number.isFinite(n)) {
      return -1;
    }
    return ((n & 0xFFFFFF) + 0x1000000) % 0x1000000;
  }
  if (typeof value !== 'string') {
    return -1;
  }
  let text: string = (value as string).trim();
  if (text.length === 0) {
    return -1;
  }
  if (text.startsWith('CUSTOM#')) {
    text = text.substring(7);
  }
  if (text.startsWith('#')) {
    text = text.substring(1);
  } else if (text.toLowerCase().startsWith('0x')) {
    text = text.substring(2);
  }
  if (text.length === 8) {
    // #AARRGGBB：去掉前两位 alpha
    text = text.substring(2);
  }
  if (text.length !== 6 && text.length !== 3) {
    return -1;
  }
  if (text.length === 3) {
    text = text.charAt(0) + text.charAt(0) + text.charAt(1) + text.charAt(1)
      + text.charAt(2) + text.charAt(2);
  }
  if (!/^[0-9a-fA-F]{6}$/.test(text)) {
    return -1;
  }
  const n: number = parseInt(text, 16);
  return Number.isFinite(n) ? n : -1;
}

/** 主题条目列表 → 主题包 JSON 文本 */
export function exportThemePack(entries: CustomThemeEntry[], nowMs: number = Date.now()): string {
  const themes: ESObject[] = [];
  for (let i = 0; i < entries.length; i++) {
    const e: CustomThemeEntry = entries[i];
    const row: Record<string, ESObject> = {
      'name': e.name,
      'seed': toHex6(e.seed),
      'createdAt': e.createdAt
    };
    themes.push(row as ESObject);
  }
  const root: Record<string, ESObject> = {
    'format': THEME_PACK_FORMAT,
    'version': THEME_PACK_VERSION,
    'exportedAt': nowMs > 0 ? Math.floor(nowMs) : Date.now(),
    'themes': themes
  };
  return JsonUtils.stringifyPretty(root, 2);
}

function collectItems(value: ESObject): ESObject[] {
  if (value === null || value === undefined) {
    return [];
  }
  if (Array.isArray(value)) {
    return value as ESObject[];
  }
  if (JsonUtils.isPlainObject(value)) {
    const obj: Record<string, ESObject> = value as Record<string, ESObject>;
    const themes: ESObject = obj['themes'];
    if (Array.isArray(themes)) {
      return themes as ESObject[];
    }
    return [value];
  }
  return [];
}

/** 主题包 / 通用主题 JSON → 自定义主题条目列表 */
export function parseThemePack(text: string): ThemePackParseResult {
  const result = new ThemePackParseResult();
  let src: string = text === undefined || text === null ? '' : text;
  if (src.length > 0 && src.charCodeAt(0) === 0xFEFF) {
    src = src.substring(1);
  }
  src = src.trim();
  if (src.length === 0) {
    result.error = '主题包内容为空';
    return result;
  }
  const parsed: ESObject = JsonUtils.parseValue(src);
  if (parsed === null) {
    result.error = '主题包不是合法 JSON';
    return result;
  }
  const items: ESObject[] = collectItems(parsed);
  if (items.length === 0) {
    result.error = '主题包 JSON 里没有主题条目';
    return result;
  }
  const byId: Map<string, CustomThemeEntry> = new Map<string, CustomThemeEntry>();
  const order: string[] = [];
  for (let i = 0; i < items.length; i++) {
    const item: ESObject = items[i];
    if (!JsonUtils.isPlainObject(item)) {
      result.skipped++;
      continue;
    }
    const obj: Record<string, ESObject> = item as Record<string, ESObject>;
    let seed: number = -1;
    for (let k = 0; k < SEED_KEYS.length && seed < 0; k++) {
      seed = themeSeedFromValue(obj[SEED_KEYS[k]]);
    }
    if (seed < 0) {
      result.skipped++;
      continue;
    }
    const id: string = schemeNameOfSeed(seed);
    const rawName: string = JsonUtils.getString(obj, 'name',
      JsonUtils.getString(obj, 'themeName',
        JsonUtils.getString(obj, 'title', '')));
    const name: string = rawName.trim().length > 0 ? rawName.trim() : `主题 ${id.substring(7)}`;
    const createdAt: number = JsonUtils.getInt(obj, 'createdAt', 0);
    const entry: CustomThemeEntry = new CustomThemeEntry(id, name, seed,
      createdAt > 0 ? createdAt : Date.now());
    if (!byId.has(id)) {
      byId.set(id, entry);
      order.push(id);
    } else {
      // 同一套主题重复出现：保留先出现的名称/时间，计为跳过
      result.skipped++;
    }
  }
  for (let i = 0; i < order.length; i++) {
    const e: CustomThemeEntry | undefined = byId.get(order[i]);
    if (e !== undefined) {
      result.entries.push(e);
    }
  }
  if (result.entries.length === 0) {
    result.error = '主题包 JSON 里没有可识别的主色';
    return result;
  }
  result.ok = true;
  return result;
}
