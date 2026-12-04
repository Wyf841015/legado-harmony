import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
/**
 * 翻译（设置 → 翻译）。
 *
 * 对照 legado-with-MD3 上游路由 MainRouteSettingsTranslation。
 * 具体设置项定义在 settings/SettingsPageDefs.ets（配置驱动），
 * 渲染与持久化统一走 ui/SettingsListShell.ets —— 本文件只负责把配置挂到壳上。
 *
 * 注意：@Entry 的 build 根节点必须是容器组件，所以自定义组件外面包了一层 Column。
 */
import { SettingsListShell } from '../ui/SettingsListShell';
import { SETTINGS_TRANSLATION_GROUPS } from '../settings/SettingsPageDefs';

@Entry
@Component
struct SettingsTranslationPage {
  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Column() {
      SettingsListShell({
        title: '翻译',
        groups: SETTINGS_TRANSLATION_GROUPS
      })
    }
    .width('100%')
    .height('100%')
    .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
  }
}
