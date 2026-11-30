/**
 * 「我的」页 —— 功能入口聚合页。
 *
 * **逐项对照** legado-with-MD3 上游实现（本地参考副本 /vol2/1000/legado-ref）：
 *   app/src/main/java/io/legado/app/ui/main/my/MyScreen.kt（329 行）
 *   · Web 服务卡片：web_service + web_service_desc（用浏览器写源或看书）+ 开关
 *   · 分区「规则」(rule_segment)：书源管理（含描述）/ 替换净化 / TXT 目录规则 / 字典规则 / 标签规则
 *   · 分区「其它」(other)：AI 对话 / 设置 / 书签 / 阅读记录 / 缓存管理 / 文件管理 / 关于 / 退出
 *   文案与上游 values-zh-rCN/strings.xml 逐字一致。
 *
 * 已接线（本工程已有页面）：书源管理 → BookSourcePage；设置 → SettingsPage；缓存管理 → CacheManagePage。
 * 尚未移植的模块：入口照常展示，点击给明确提示（不做静默无反应，也不做假跳转白屏）。
 * 退出：破坏性操作，按 HarmonyOS 规范二次确认后 terminateSelf()。
 *
 * HarmonyOS 7 规范落地：左右边缘 16vp、区块间距 24vp、卡片圆角 16vp、触控 ≥44vp、
 * 顶部标题栏沉浸光感 ULTRA_THIN、底部页签沉浸光感 THIN。
 */
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { BottomNav, MainTab, routeOfTab, labelOfTab } from '../ui/BottomNav';
import { AppListItem } from '../ui/ListItem';
import { ToastHelper } from '../ui/ToastHelper';
import { WebServiceManager } from '../service/WebServiceManager';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_GAP_TEXT_V, HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_L,
  HMOS_FONT_CAPTION_M, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON, HMOS_FONT_BODY_L
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 未显式传入色板时的兜底：优先 AppStorage 全局色板，否则 MD3 亮色基准 */
function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 未移植模块的统一提示（避免「点了没反应」） */
function notPorted(name: string): void {
  ToastHelper.short(`「${name}」尚未移植（上游有该模块，本工程待实现）`);
}

/** 菜单条目数据（纯数据类；ArkTS 禁裸对象字面量） */
class MenuItem {
  title: string = '';
  subtitle: string = '';
  glyph: string = '';
  /** HarmonyOS 7 矢量图标名（mk 第三参数传的就是它） */
  icon: string = '';
  /** 目标路由；空串 = 未移植（点击提示）；'EXIT' = 特殊行为 */
  route: string = '';
  arrow: boolean = true;
  divider: boolean = true;

  constructor(title: string, subtitle: string, glyph: string, route: string,
    arrow: boolean, divider: boolean) {
    this.title = title;
    this.subtitle = subtitle;
    this.glyph = glyph;
    this.icon = glyph;
    this.route = route;
    this.arrow = arrow;
    this.divider = divider;
  }
}

@Component
export struct MyPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  /** Web 服务：与 WebServicePage 读同一份进程级状态 */
  @State private webServiceOn: boolean = false;
  @State private webServiceAddress: string = '';
  @State private webServiceBusy: boolean = false;
  /** 退出二次确认 */
  @State private showExitConfirm: boolean = false;

  aboutToAppear(): void {
    this.syncWebService();
  }

  private syncWebService(): void {
    const mgr: WebServiceManager = WebServiceManager.get();
    this.webServiceOn = mgr.isRunning();
    this.webServiceAddress = mgr.address();
  }

  /** 上游 MyScreen 的 ToggleWebService：本页即可开关，不必进子页 */
  private async toggleWebService(on: boolean): Promise<void> {
    if (this.webServiceBusy) {
      return;
    }
    this.webServiceBusy = true;
    try {
      const mgr: WebServiceManager = WebServiceManager.get();
      if (on) {
        const ok: boolean = await mgr.start(mgr.port());
        if (!ok) {
          ToastHelper.short(`Web 服务启动失败：${mgr.error()}`);
        }
      } else {
        await mgr.stop();
      }
      this.syncWebService();
      ToastHelper.short(on && this.webServiceOn ? 'Web 服务已启动' : 'Web 服务已停止');
    } finally {
      this.webServiceBusy = false;
    }
  }

  private copyWebAddress(): void {
    if (this.webServiceAddress.length === 0) {
      ToastHelper.short('服务未启动，没有可复制的地址');
      return;
    }
    const data: pasteboard.PasteData = pasteboard.createData(
      pasteboard.MIMETYPE_TEXT_PLAIN, this.webServiceAddress);
    pasteboard.getSystemPasteboard().setData(data).then((): void => {
      ToastHelper.short('地址已复制');
    }).catch((e: Error): void => {
      ToastHelper.short(`复制失败：${e.message}`);
    });
  }

  private openWebAddress(): void {
    if (this.webServiceAddress.length === 0) {
      ToastHelper.short('服务未启动，没有可打开的地址');
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    ctx.startAbility({
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: this.webServiceAddress
    }).catch((e: Error): void => {
      ToastHelper.short(`打开浏览器失败：${e.message}`);
    });
  }

  private go(route: string): void {
    if (route.length === 0) {
      return;
    }
    router.pushUrl({ url: route }).catch((e: Error) => {
      ToastHelper.short(`打开失败：${e.message}`);
    });
  }

  /** 退出应用（二次确认后调用） */
  private doExit(): void {
    this.showExitConfirm = false;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      ctx.terminateSelf();
    } catch (e) {
      ToastHelper.short('退出失败：' + (e as Error).message);
    }
  }

  private mk(title: string, subtitle: string, glyph: string, route: string,
    arrow: boolean, divider: boolean): MenuItem {
    return new MenuItem(title, subtitle, glyph, route, arrow, divider);
  }

  /** 规则分区（顺序对照 MyScreen.kt） */
  private ruleItems(): MenuItem[] {
    return [
      this.mk('书源管理', '新建 • 导入 • 编辑或管理书源', 'source', 'pages/BookSourcePage', true, true),
      this.mk('替换净化', '', 'filter', 'pages/ReplaceRulePage', true, true),
      this.mk('TXT 目录规则', '', 'list', 'pages/TxtTocRulePage', true, true),
      this.mk('字典规则', '', 'dictionary', 'pages/DictRulePage', true, true),
      this.mk('标签规则', '', 'tag', 'pages/HighlightTagRulePage', true, false),
      this.mk('高亮与自动分组', '正文高亮样式 / 按标签自动分组', 'tag', 'pages/HighlightGroupRulePage', true, false),
    ];
  }

  /** 其它分区（AI 对话→设置→书签→阅读记录→缓存管理→文件管理→关于→退出） */
  private otherItems(): MenuItem[] {
    return [
      this.mk('AI 对话', '', 'ai', 'pages/AiChatPage', true, true),
      this.mk('AI 服务商', '配置服务商与默认模型', 'ai', 'pages/AiProfilesPage', true, true),
      this.mk('AI 设置', '服务商连接、模型名、提示词', 'settings', 'pages/AiSettingsPage', true, true),
      this.mk('设置', '', 'settings', 'pages/SettingsPage', true, true),
      this.mk('书签', '', 'bookmark', 'pages/BookmarkPage', true, true),
      this.mk('阅读记录', '', 'history', 'pages/ReadRecordPage', true, true),
      this.mk('缓存管理', '', 'storage', 'pages/CacheManagePage', true, true),
      this.mk('文件管理', '', 'folder', 'pages/FileManagePage', true, true),
      this.mk('关于', '', 'info', 'pages/AboutPage', true, true),
      this.mk('退出', '', 'close', 'EXIT', false, false),
    ];
  }

  build() {
    Stack() {
      Column() {
        this.topBar()

        Scroll() {
          Column() {
            // ── Web 服务卡片（对齐上游 WebServiceSettingBlock） ──
            Column() {
              AppListItem({
                title: 'Web 服务',
                subtitle: this.webServiceOn && this.webServiceAddress.length > 0
                  ? this.webServiceAddress : '用浏览器写源或看书',
                iconText: '\u2318',
                showDivider: false,
                colors: this.colors,
                onItemClick: (): void => {
                  this.go('pages/WebServicePage');
                },
                trailingSlot: (): void => {
                  this.webToggle()
                }
              })
              // 上游 AnimatedVisibility(visible = isWebServiceRun)：开服务后才出现
              if (this.webServiceOn) {
                Row() {
                  Text('复制地址')
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.primary)
                    .height(HMOS_TOUCH_TARGET_MIN)
                    .layoutWeight(1)
                    .textAlign(TextAlign.Center)
                    .borderRadius(HMOS_RADIUS_BUTTON)
                    .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
                    .onClick((): void => {
                      this.copyWebAddress();
                    })
                  Text('浏览器打开')
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.primary)
                    .height(HMOS_TOUCH_TARGET_MIN)
                    .layoutWeight(1)
                    .textAlign(TextAlign.Center)
                    .borderRadius(HMOS_RADIUS_BUTTON)
                    .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
                    .margin({ left: 12 })
                    .onClick((): void => {
                      this.openWebAddress();
                    })
                }
                .width('100%')
                .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, bottom: HMOS_GAP_CARD })
              }
            }
            .width('100%')
            .borderRadius(HMOS_RADIUS_CARD)
            .backgroundColor(this.colors.surfaceContainerLow)
            .clip(true)

            this.sectionTitle('规则')
            this.menuCard(this.ruleItems())

            this.sectionTitle('其它')
            this.menuCard(this.otherItems())

            Blank().height(HMOS_GAP_SECTION)
          }
          .width('100%')
          // 底部导航是 Stack 叠加层，Scroll 必须留出它 + 安全区的高度，
          // 否则最后一项（缓存管理）会被底栏盖住（真机 P0）。
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 88 })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)

        // ── 底部 5 项导航 ──
}
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)

      if (this.showExitConfirm) {
        this.exitConfirmOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }

  /* ─────────── UI 片段 ─────────── */

  /** 列表右侧开关：包一层 Row 拦掉触摸冒泡，否则切开关会同时跳进 WebServicePage */
  @Builder
  webToggle() {
    Row() {
      Toggle({ type: ToggleType.Switch, isOn: this.webServiceOn })
        .enabled(!this.webServiceBusy)
        .onChange((on: boolean): void => {
          this.toggleWebService(on);
        })
    }
    .onTouch((event: TouchEvent): void => {
      event.stopPropagation();
    })
  }

  @Builder
  topBar() {
    Row() {
      Text('我的')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
      Blank()
    }
    .width('100%')
    .height(HMOS_TITLE_BAR_HEIGHT)
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.colors.surface)
    // 顶部悬浮组件 → 沉浸光感 ULTRA_THIN（规范）
    .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))
  }

  @Builder
  sectionTitle(text: string) {
    Text(text)
      .fontSize(HMOS_FONT_CAPTION_L)
      .fontColor(this.colors.onSurfaceVariant)
      .width('100%')
      .padding({ left: HMOS_GAP_CARD, top: HMOS_GAP_SECTION, bottom: HMOS_GAP_TEXT_V * 4 })
  }

  /** 一组条目共用一个圆角卡片（子项自带分隔线） */
  @Builder
  menuCard(items: MenuItem[]) {
    Column() {
      ForEach(items, (it: MenuItem) => {
        AppListItem({
          title: it.title,
          subtitle: it.subtitle,
          iconName: it.icon,
          showArrow: it.arrow,
          showDivider: it.divider,
          destructive: it.route === 'EXIT',
          colors: this.colors,
          onItemClick: (): void => {
            if (it.route === 'EXIT') {
              this.showExitConfirm = true;
            } else if (it.route.length > 0) {
              this.go(it.route);
            } else {
              notPorted(it.title);
            }
          }
        })
      }, (it: MenuItem) => it.title)
    }
    .width('100%')
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .clip(true)
  }

  /** 退出二次确认（破坏性操作：明确后果 + 取消/确认） */
  @Builder
  exitConfirmOverlay() {
    Column() {
      Column() {
        Text('退出应用')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text('退出后将停止书架同步与朗读播放，确定退出？')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ bottom: 16 })
        Row() {
          Text('取消')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.primary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
            .onClick((): void => {
              this.showExitConfirm = false;
            })
          Text('退出')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onError)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.error)
            .margin({ left: 12 })
            .onClick((): void => {
              this.doExit();
            })
        }
        .width('100%')
      }
      .width('82%')
      .padding(HMOS_MARGIN_SIDE)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
    .onClick((): void => {
      this.showExitConfirm = false;
    })
  }
}
