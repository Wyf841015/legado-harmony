import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
/**
 * 下载与缓存（设置 → 下载与缓存）。
 *
 * 对照 legado-with-MD3 上游路由 MainRouteSettingsDownloadCache。
 * 具体设置项定义在 settings/SettingsPageDefs.ets（配置驱动），
 * 渲染与持久化统一走 ui/SettingsListShell.ets —— 本文件只负责把配置挂到壳上。
 *
 * 注意：@Entry 的 build 根节点必须是容器组件，所以自定义组件外面包了一层 Column。
 */
import { SettingsListShell } from '../ui/SettingsListShell';
import { SETTINGS_DOWNLOAD_GROUPS } from '../settings/SettingsPageDefs';

@Entry
@Component
struct SettingsDownloadPage {
  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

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
      SettingsListShell({
        title: '下载与缓存',
        groups: SETTINGS_DOWNLOAD_GROUPS
      })
    }
    .width('100%')
    .height('100%')
    .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
  }
}
