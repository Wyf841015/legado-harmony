import { bundleManager, common } from '@kit.AbilityKit';
import { UIContext } from '@kit.ArkUI';
import { AppPrefs } from './AppPrefs';
import { releaseNotesFor } from './ReleaseNotes';
import { openNoticeDialog } from './NoticeDialog';

/**
 * 更新后首次启动弹出当前版本更新说明。
 *
 * 放在 Ability 层调用，避免应用恢复到非首页时 HomePage.aboutToAppear 不触发导致提示丢失；
 * MainTabsPage 也调用一次兜底，靠 launchNoticeShowing 单飞防止重复弹窗。
 * 按版本号落盘确认标记（`release_notes_seen_<version>`），同一版本只弹一次，
 * 升级到新版本后自动再弹。
 */
let launchNoticeShowing: boolean = false;

/** 生成某个版本的「已读」偏好键 */
export function releaseNotesAckKey(version: string): string {
  return `release_notes_seen_${version}`;
}

export async function showLaunchNotices(uiContext: UIContext, ctx: common.Context): Promise<void> {
  if (launchNoticeShowing) {
    return;
  }
  launchNoticeShowing = true;
  try {
    await showLaunchNoticesInner(uiContext, ctx);
  } finally {
    launchNoticeShowing = false;
  }
}

async function showLaunchNoticesInner(uiContext: UIContext, ctx: common.Context): Promise<void> {
  let version: string = '';
  try {
    const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
    version = info.versionName;
  } catch (_e) {
    return;
  }
  if (version.length === 0) {
    return;
  }
  const ackKey: string = releaseNotesAckKey(version);
  const seen: number = await AppPrefs.getNumber(ctx, ackKey, 0);
  if (seen !== 0) {
    return;
  }
  // 先落确认标记，避免 Ability 与首页两个入口并发打开两个弹窗
  await AppPrefs.setNumber(ctx, ackKey, 1);
  openNoticeDialog(uiContext, '版本更新', releaseNotesFor(version));
}

/** 手动入口：关于页查看当前 / 全部版本更新说明 */
export function showTextDialog(uiContext: UIContext, title: string, message: string,
  raw: boolean = false): void {
  openNoticeDialog(uiContext, title, message, undefined, raw);
}
