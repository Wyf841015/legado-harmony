/**
 * 自定义主题的持久化与切换（薄壳）。
 *
 * 配色派生在 theme/CustomThemeRegistry.ets（纯函数），这里只做：
 *   · preferences 读写已保存的自定义主题列表；
 *   · 把某个种子色应用到全局（写 AppStorage 的 appColorScheme / appColorSchemeName，
 *     与 SettingsViewModel.applyTheme 同一口径）。
 */
import { common } from '@kit.AbilityKit';
import { AppPrefs } from '../utils/AppPrefs';
import { Md3ColorScheme } from '../theme/ThemeTokens';
import { ColorSchemes } from '../theme/ColorScheme';
import {
  CustomThemeEntry, schemeNameOfSeed, encodeEntries, decodeEntries, upsertEntry, removeEntry
} from '../theme/CustomThemeRegistry';

/** preferences key */
export const CUSTOM_THEMES_KEY: string = 'customThemes';
/** AppStorage 键（与 EntryAbility / 各页 @StorageLink 一致） */
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const APP_COLOR_SCHEME_NAME_KEY: string = 'appColorSchemeName';

/** 读已保存列表 */
export async function loadCustomThemes(ctx: common.Context): Promise<CustomThemeEntry[]> {
  try {
    const text: string = await AppPrefs.getString(ctx, CUSTOM_THEMES_KEY, '');
    return decodeEntries(text);
  } catch (e) {
    return [];
  }
}

/** 保存列表 */
export async function saveCustomThemes(ctx: common.Context,
  entries: CustomThemeEntry[]): Promise<void> {
  try {
    await AppPrefs.setString(ctx, CUSTOM_THEMES_KEY, encodeEntries(entries));
  } catch (e) {
    console.warn('[CustomTheme] 保存列表失败: ' + `${e}`);
  }
}

/** 新增/覆盖一条并落盘，返回新列表 */
export async function saveCustomTheme(ctx: common.Context, name: string, seed: number,
  entries: CustomThemeEntry[]): Promise<CustomThemeEntry[]> {
  const schemeName: string = schemeNameOfSeed(seed);
  const entry: CustomThemeEntry = new CustomThemeEntry(schemeName,
    name.trim().length > 0 ? name.trim() : `自定义 ${schemeName.substring(7)}`,
    seed, Date.now());
  const next: CustomThemeEntry[] = upsertEntry(entries, entry);
  await saveCustomThemes(ctx, next);
  return next;
}

/** 批量合并导入主题（同 id 覆盖名称/时间），一次落盘 */
export async function mergeCustomThemes(ctx: common.Context, entries: CustomThemeEntry[],
  incoming: CustomThemeEntry[]): Promise<CustomThemeEntry[]> {
  let next: CustomThemeEntry[] = entries;
  for (let i = 0; i < incoming.length; i++) {
    next = upsertEntry(next, incoming[i]);
  }
  await saveCustomThemes(ctx, next);
  return next;
}

/** 删除一条并落盘，返回新列表 */
export async function deleteCustomTheme(ctx: common.Context, id: string,
  entries: CustomThemeEntry[]): Promise<CustomThemeEntry[]> {
  const next: CustomThemeEntry[] = removeEntry(entries, id);
  await saveCustomThemes(ctx, next);
  return next;
}

/**
 * 应用某个种子色的主题（全应用换肤）。
 * @param seed 0xRRGGBB
 * @param dark 当前深浅色
 * @returns 实际生效的配色名
 */
export function applyCustomTheme(seed: number, dark: boolean): string {
  const name: string = schemeNameOfSeed(seed);
  const scheme: Md3ColorScheme = ColorSchemes.resolve(dark, name, false, false);
  AppStorage.setOrCreate(APP_COLOR_SCHEME_KEY, scheme);
  AppStorage.setOrCreate(APP_COLOR_SCHEME_NAME_KEY, name);
  return name;
}
