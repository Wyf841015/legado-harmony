/**
 * 网络状态探测（对应下载设置 `download.wifiOnly`）。
 *
 * 用 @ohos.net.connection 的同步 API 判断当前默认网络是否为 Wi-Fi：
 *   · getDefaultNetSync() 无可用网络时会抛异常 → 按"非 Wi-Fi"处理（保守，不自动下载）；
 *   · getNetCapabilitiesSync(handle).bearerTypes 含 NET_WIFI 即为 Wi-Fi。
 *
 * 之所以用同步 API：BookDownloader.start() 是 async 但对网络判断只需瞬时值，
 * 且要在 prepareQueue 之前同步拦截，避免引入额外的 Promise 链。
 */
import { connection } from '@kit.NetworkKit';
import { SettingsBridge, KEY_DOWNLOAD_WIFI_ONLY } from './SettingsBridge';

const TAG: string = '[NetworkStatus]';

/** 当前默认网络是否为 Wi-Fi；判定失败一律返回 false（保守） */
export function isWifi(): boolean {
  try {
    const handle: connection.NetHandle = connection.getDefaultNetSync();
    if (handle === null || handle === undefined || handle.netId <= 0) {
      return false;
    }
    const caps: connection.NetCapabilities = connection.getNetCapabilitiesSync(handle);
    const types: connection.NetBearType[] = caps.bearerTypes;
    for (let i = 0; i < types.length; i++) {
      if (types[i] === connection.NetBearType.BEARER_WIFI) {
        return true;
      }
    }
    return false;
  } catch (e) {
    console.warn(`${TAG} isWifi failed: ${e}`);
    return false;
  }
}

/** 是否允许现在下载：wifiOnly 关闭 → 总是允许；开启 → 仅 Wi-Fi 允许 */
export function canAutoDownload(): boolean {
  const wifiOnly: boolean = SettingsBridge.bool(KEY_DOWNLOAD_WIFI_ONLY, true);
  if (!wifiOnly) {
    return true;
  }
  return isWifi();
}

/** 网络类型文本（供 UI 展示） */
export function networkTypeName(): string {
  if (isWifi()) {
    return 'Wi-Fi';
  }
  return '移动网络/无网络';
}
