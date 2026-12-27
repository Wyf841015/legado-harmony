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

/**
 * 启动闪屏闸门：系统启动窗口是静态资源，用户选中图标的展示改由 MainTabsPage 的
 * SplashOverlay 完成（约 2.7s）。首弹若在这之前弹出会盖住闪屏，所以排队等闪屏结束。
 * 兜底 3.2s 自动放行，保证闪屏异常时更新说明仍不会出现丢失。
 */
let splashFinished: boolean = false;
let splashWaiters: Array<() => void> = [];
let splashFallbackTimer: number = -1;

/** 闪屏结束（或跳过）时调用，放行已排队的更新说明首弹 */
export function releaseLaunchNotices(): void {
  if (splashFinished) {
    return;
  }
  splashFinished = true;
  if (splashFallbackTimer >= 0) {
    clearTimeout(splashFallbackTimer);
    splashFallbackTimer = -1;
  }
  const list: Array<() => void> = splashWaiters;
  splashWaiters = [];
  for (let i = 0; i < list.length; i++) {
    list[i]();
  }
}

function waitForSplash(): Promise<void> {
  if (splashFinished) {
    return Promise.resolve();
  }
  if (splashFallbackTimer < 0) {
    splashFallbackTimer = setTimeout((): void => {
      releaseLaunchNotices();
    }, 3200);
  }
  return new Promise<void>((resolve: () => void): void => {
    splashWaiters.push(resolve);
  });
}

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
  // 等启动闪屏收场再弹，避免自定义弹窗盖在选中图标的闪屏动画上
  await waitForSplash();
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
