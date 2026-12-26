/**
 * 气泡（设置 → 气泡）。
 *
 * 对照 legado-with-MD3 上游路由 MainRouteSettingsBubble。
 * 具体设置项定义在 settings/SettingsPageDefs.ets（配置驱动），
 * 渲染与持久化统一走 ui/SettingsListShell.ets —— 本文件只负责把配置挂到壳上，
 * 外加气泡包 ZIP 的导入 / 导出入口（数据落 <filesDir>/bubblePackages）。
 *
 * 注意：@Entry 的 build 根节点必须是容器组件，所以自定义组件外面包了一层 Column。
 */
import { common } from '@kit.AbilityKit';
import { picker } from '@kit.CoreFileKit';
import { SettingsListShell } from '../ui/SettingsListShell';
import { SETTINGS_BUBBLE_GROUPS } from '../settings/SettingsPageDefs';
import { ToastHelper } from '../ui/ToastHelper';
import { BubblePackageManager } from '../service/BubblePackageManager';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { HMOS_FONT_CAPTION_L, HMOS_MARGIN_SIDE } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { ResourceColorTokens } from '../theme/ResourceColorTokens';

@Entry
@Component
struct SettingsBubblePage {
@StorageLink('appColorScheme') private colors: Md3ColorScheme = ThemeTokens.current();
  /** 从 ZIP 导入气泡包（整份校验通过才替换） */
  private async importPackages(): Promise<void> {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    try {
      const opts: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      opts.fileSuffixFilters = ['.zip'];
      const uris: string[] = await new picker.DocumentViewPicker(ctx).select(opts);
      if (uris.length === 0) {
        return;
      }
      const result = await BubblePackageManager.importZip(ctx, uris[0]);
      if (!result.ok) {
        ToastHelper.long('导入失败：' + result.error);
        return;
      }
      ToastHelper.short(`已安装 ${result.installed.length} 个气泡包` +
        (result.skipped > 0 ? `，跳过 ${result.skipped} 个坏包` : ''));
    } catch (raw) {
      ToastHelper.short('导入失败：' + (raw instanceof Error ? raw.message : String(raw)));
    }
  }

  /** 导出本地气泡包为 ZIP */
  private async exportPackages(): Promise<void> {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    try {
      const opts: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      opts.newFileNames = [`bubble_packages_${Date.now()}.zip`];
      const uris: string[] = await new picker.DocumentViewPicker(ctx).save(opts);
      if (uris.length === 0) {
        return;
      }
      const count: number = await BubblePackageManager.exportZip(ctx, uris[0]);
      ToastHelper.short(`已导出 ${count} 个气泡包`);
    } catch (raw) {
      ToastHelper.short('导出失败：' + (raw instanceof Error ? raw.message : String(raw)));
    }
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Column() {
      Row() {
        Text('导入气泡包 ZIP')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(ResourceColorTokens.font_primary(this.colors))
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .padding({ top: 10, bottom: 10 })
          .onClick((): void => {
            this.importPackages();
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('导出气泡包 ZIP')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(ResourceColorTokens.font_primary(this.colors))
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .padding({ top: 10, bottom: 10 })
          .onClick((): void => {
            this.exportPackages();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })

      SettingsListShell({
        title: '气泡',
        groups: SETTINGS_BUBBLE_GROUPS
      })
        .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
  }
}
