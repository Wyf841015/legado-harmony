/**
 * 应用图标库管理（参照 tvbox-harmony 的 AppIconManager）。
 *
 * - 18 枚图标来自 design/icon-showcase.html（3 套造型 × 6 种色系），
 *   已落到 entry/src/main/resources/base/media/app_icon_<id>.png，
 *   并在 AppScope/app.json5 的 alternateIcons 中声明。
 * - API 26+ 通过 bundleManager.setAlternateIcon 运行时切换桌面图标；
 * - 用户选择走 AppPrefs 持久化，并通过 AppStorage('appIconId') 驱动界面即时刷新。
 */
import { bundleManager } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { AppPrefs } from './AppPrefs';

export const APP_ICON_STORAGE_KEY: string = 'appIconId';
export const PREF_APP_ICON_ID: string = 'app.icon.id';
/** 默认图标：延续原绿金血脉的「开卷 · 松墨鎏金」 */
export const DEFAULT_APP_ICON_ID: string = 'a_pine_gold';

export interface AppIconItem {
  id: string;
  label: string;
  res: Resource;
}

/** 顺序与 AppScope/app.json5 alternateIcons 一致 */
export const APP_ICONS: AppIconItem[] = [
  { id: 'a_pine_gold', label: '开卷 · 松墨鎏金', res: $r('app.media.app_icon_a_pine_gold') },
  { id: 'a_ocean_mint', label: '开卷 · 深海冰青', res: $r('app.media.app_icon_a_ocean_mint') },
  { id: 'a_royal_gold', label: '开卷 · 群青鎏金', res: $r('app.media.app_icon_a_royal_gold') },
  { id: 'a_ivory_ink', label: '开卷 · 象牙墨蓝', res: $r('app.media.app_icon_a_ivory_ink') },
  { id: 'a_terracotta', label: '开卷 · 赤陶奶油', res: $r('app.media.app_icon_a_terracotta') },
  { id: 'a_violet_lilac', label: '开卷 · 暮紫柔光', res: $r('app.media.app_icon_a_violet_lilac') },
  { id: 'b_pine_gold', label: '折页 · 松墨鎏金', res: $r('app.media.app_icon_b_pine_gold') },
  { id: 'b_ocean_mint', label: '折页 · 深海冰青', res: $r('app.media.app_icon_b_ocean_mint') },
  { id: 'b_royal_gold', label: '折页 · 群青鎏金', res: $r('app.media.app_icon_b_royal_gold') },
  { id: 'b_ivory_ink', label: '折页 · 象牙墨蓝', res: $r('app.media.app_icon_b_ivory_ink') },
  { id: 'b_terracotta', label: '折页 · 赤陶奶油', res: $r('app.media.app_icon_b_terracotta') },
  { id: 'b_violet_lilac', label: '折页 · 暮紫柔光', res: $r('app.media.app_icon_b_violet_lilac') },
  { id: 'c_pine_gold', label: '流光 · 松墨鎏金', res: $r('app.media.app_icon_c_pine_gold') },
  { id: 'c_ocean_mint', label: '流光 · 深海冰青', res: $r('app.media.app_icon_c_ocean_mint') },
  { id: 'c_royal_gold', label: '流光 · 群青鎏金', res: $r('app.media.app_icon_c_royal_gold') },
  { id: 'c_ivory_ink', label: '流光 · 象牙墨蓝', res: $r('app.media.app_icon_c_ivory_ink') },
  { id: 'c_terracotta', label: '流光 · 赤陶奶油', res: $r('app.media.app_icon_c_terracotta') },
  { id: 'c_violet_lilac', label: '流光 · 暮紫柔光', res: $r('app.media.app_icon_c_violet_lilac') },
];

export function getAppIconById(id: string): AppIconItem {
  for (let i = 0; i < APP_ICONS.length; i++) {
    if (APP_ICONS[i].id === id) {
      return APP_ICONS[i];
    }
  }
  return APP_ICONS[0];
}

/** 当前设备是否支持运行时切换桌面图标（API 26+） */
export function isAlternateIconSupported(): boolean {
  try {
    return typeof bundleManager.setAlternateIcon === 'function';
  } catch (e) {
    return false;
  }
}

/** 启动时读取持久化选择并写入 AppStorage */
export async function initAppIcon(ctx: common.Context): Promise<string> {
  let id: string = DEFAULT_APP_ICON_ID;
  try {
    id = await AppPrefs.getString(ctx, PREF_APP_ICON_ID, DEFAULT_APP_ICON_ID);
  } catch (e) {
    id = DEFAULT_APP_ICON_ID;
  }
  const valid: AppIconItem = getAppIconById(id);
  AppStorage.setOrCreate<string>(APP_ICON_STORAGE_KEY, valid.id);
  return valid.id;
}

/**
 * 切换图标：桌面图标 + 应用内 UI + 持久化。
 * @returns 桌面图标是否切换成功（false 时应用内图标仍已切换）
 */
export async function applyAppIcon(ctx: common.Context, id: string): Promise<boolean> {
  const icon: AppIconItem = getAppIconById(id);
  let desktopOk: boolean = false;
  if (isAlternateIconSupported()) {
    try {
      await bundleManager.setAlternateIcon(icon.id);
      desktopOk = true;
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      console.warn(`[AppIconManager] setAlternateIcon failed: ${err.code} ${err.message}`);
    }
  }
  try {
    await AppPrefs.setString(ctx, PREF_APP_ICON_ID, icon.id);
  } catch (e) {
    // 持久化失败不影响本次会话切换
  }
  AppStorage.setOrCreate<string>(APP_ICON_STORAGE_KEY, icon.id);
  return desktopOk;
}
