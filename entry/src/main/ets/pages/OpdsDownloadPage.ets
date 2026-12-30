/**
 * OPDS 后台下载任务页
 *
 * 查看 OpdsDownloadManager 的任务列表，支持暂停/继续/停止/删除/重试/清空已完成。
 * 任务在单例里后台跑，本页只是观察 AppStorage 发布的数组快照（整体替换引用触发刷新）。
 */
import { router } from '@kit.ArkUI';
import { ToastHelper } from '../ui/ToastHelper';
import { HIcon } from '../ui/HarmonyIcon';
import { AppDialog } from '../ui/AppDialog';
import { HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_M,
  HMOS_MARGIN_SIDE, HMOS_RADIUS_CARD, HMOS_RADIUS_FULL,
  HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN, HMOS_GAP_CARD } from '../theme/HmosTokens';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import {
  OpdsDownloadManager, OpdsTask, OPDS_TASKS_KEY,
  OPDS_TASK_DONE, OPDS_TASK_FAILED, OPDS_TASK_CANCELLED, OPDS_TASK_PAUSED
} from '../net/OpdsDownloadManager';
import { AppButton, APP_BTN_LG, APP_BTN_MD, APP_BTN_NEUTRAL, APP_BTN_PRIMARY, APP_BTN_TEXT } from '../ui/AppButton';
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct OpdsDownloadPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  @StorageLink(OPDS_TASKS_KEY) private tasks: OpdsTask[] = [];
  private manager: OpdsDownloadManager = OpdsDownloadManager.shared();
  private refreshTimer: number = 0;

  aboutToAppear(): void {
    this.refreshTasks();
    // @StorageLink 深拷贝已能触发刷新；再加 1s 定时兜底，防后台任务在页面后台时状态滞后
    this.refreshTimer = setInterval((): void => { this.refreshTasks(); }, 1000);
  }

  aboutToDisappear(): void {
    if (this.refreshTimer !== 0) {
      clearInterval(this.refreshTimer);
      this.refreshTimer = 0;
    }
  }

  onPageShow(): void {
    this.refreshTasks();
  }

  private refreshTasks(): void {
    this.tasks = this.manager.tasksSnapshot();
  }

  private stateColor(state: string): number {
    if (state === OPDS_TASK_DONE) return this.colors.primary;
    if (state === OPDS_TASK_FAILED) return this.colors.error;
    if (state === OPDS_TASK_CANCELLED || state === OPDS_TASK_PAUSED) return this.colors.onSurfaceVariant;
    return this.colors.primary;
  }

  private runAction(task: OpdsTask, action: string): void {
    if (action === 'pause') this.manager.pause(task.id);
    else if (action === 'resume') this.manager.resume(task.id);
    else if (action === 'stop') this.manager.stop(task.id);
    else if (action === 'retry') this.manager.retry(task.id);
  }

  // HarmonyOS 7 标准页面转场：新页淡入并轻微上移，返回时加速淡出
  pageTransition() {
    PageTransitionEnter({ type: RouteType.None, duration: 300, curve: Curve.FastOutSlowIn })
      .opacity(0)
      .translate({ y: 16 })
    PageTransitionExit({ type: RouteType.None, duration: 200, curve: Curve.FastOutSlowIn })
      .opacity(0)
      .translate({ y: -8 })
  }

  build() {
    Column() {
      // 顶栏（发现页同款）
      Row() {
        Stack() {
          HIcon({ name: 'back', iconSize: 22, color: this.colors.onSurface })
        }
        .width(HMOS_TOUCH_TARGET_MIN).height(HMOS_TOUCH_TARGET_MIN)
        .borderRadius(HMOS_RADIUS_FULL)
        .accessibilityDescription('返回')
        .onClick((): void => { router.back(); })
        Column() {
          Text('下载任务').fontSize(HMOS_FONT_TITLE_M).fontColor(this.colors.onSurface)
          Text(`${this.tasks.length} 个任务`)
            .fontSize(HMOS_FONT_CAPTION_M).fontColor(this.colors.onSurfaceVariant)
        }
        .alignItems(HorizontalAlign.Start).layoutWeight(1).margin({ left: 8 })
        AppButton({
          label: '清空已完成',
          colors: this.colors,
          variant: APP_BTN_TEXT,
          sizeTier: APP_BTN_LG,
          onTap: (): void => {
            this.manager.clearFinished();
            ToastHelper.short('已清空结束的任务');
          }
        })
      }
      .width('100%')
      .height(HMOS_TITLE_BAR_HEIGHT)
      .padding({ left: 8, right: HMOS_MARGIN_SIDE })
      .alignItems(VerticalAlign.Center)
      .backgroundColor(this.colors.surface)
      .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))

      Scroll() {
        Column({ space: HMOS_GAP_CARD }) {
          ForEach(this.tasks, (task: OpdsTask) => {
            Column({ space: 8 }) {
              Row({ space: 10 }) {
                if (task.coverUrl.length > 0) {
                  Image(task.coverUrl).width(40).height(56)
                    .borderRadius(HMOS_RADIUS_CARD).objectFit(ImageFit.Cover)
                    .alt($r('app.media.app_icon'))
                }
                Column({ space: 2 }) {
                  Text(task.title).fontSize(HMOS_FONT_BODY_M).fontColor(this.colors.onSurface)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(task.phase.length > 0 ? task.phase : task.state)
                    .fontSize(HMOS_FONT_CAPTION_M).fontColor(this.stateColor(task.state))
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  if (task.error.length > 0) {
                    Text(task.error).fontSize(HMOS_FONT_CAPTION_M).fontColor(this.colors.error)
                      .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                }
                .layoutWeight(1).alignItems(HorizontalAlign.Start)
                Text(task.state).fontSize(HMOS_FONT_CAPTION_M).fontColor(this.stateColor(task.state))
              }
              .width('100%')

              if (task.isActive) {
                Progress({ value: task.percent, total: 100, type: ProgressType.Linear })
                  .width('100%').height(6).color(this.colors.primary)
              }

              Row({ space: 8 }) {
                if (task.state === OPDS_TASK_PAUSED) {
                  AppButton({
                    label: '继续',
                    colors: this.colors,
                    variant: APP_BTN_PRIMARY,
                    sizeTier: APP_BTN_MD,
                    onTap: (): void => { this.runAction(task, 'resume'); }
                  })
                } else if (task.isActive) {
                  AppButton({
                    label: '暂停',
                    colors: this.colors,
                    variant: APP_BTN_PRIMARY,
                    sizeTier: APP_BTN_MD,
                    onTap: (): void => { this.runAction(task, 'pause'); }
                  })
                }
                if (task.isActive) {
                  AppButton({
                    label: '停止',
                    colors: this.colors,
                    variant: APP_BTN_PRIMARY,
                    sizeTier: APP_BTN_MD,
                    onTap: (): void => { this.runAction(task, 'stop'); }
                  })
                } else {
                  AppButton({
                    label: '重试',
                    colors: this.colors,
                    variant: APP_BTN_PRIMARY,
                    sizeTier: APP_BTN_MD,
                    onTap: (): void => { this.runAction(task, 'retry'); }
                  })
                }
                Blank()
                AppButton({
                  label: '删除',
                  colors: this.colors,
                  variant: APP_BTN_NEUTRAL,
                  sizeTier: APP_BTN_MD,
                  onTap: (): void => { this.manager.remove(task.id); }
                })
              }
              .width('100%')
            }
            .width('100%')
            .padding(12)
            .borderRadius(HMOS_RADIUS_CARD)
            .backgroundColor(this.colors.surfaceContainerLow)
          }, (task: OpdsTask): string => `${task.id}-${task.state}-${task.percent}-${task.phase}`)

          if (this.tasks.length === 0) {
            Text('还没有下载任务。在 OPDS 目录里点「加入」，下载会在后台进行，可随时回来查看。')
              .fontSize(HMOS_FONT_CAPTION_M).fontColor(this.colors.onSurfaceVariant)
              .width('100%').textAlign(TextAlign.Center).padding(24)
          }
        }
        .width('100%')
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
      }
      .align(Alignment.Top)
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%').height('100%').backgroundColor(this.colors.surface)
  }
}
