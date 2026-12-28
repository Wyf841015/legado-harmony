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
import { BottomSheet } from '../ui/BottomSheet';
import { router } from '@kit.ArkUI';
import { HdsNavigation, HdsNavigationTitleMode, ScrollEffectType, hdsMaterial } from '@kit.UIDesignKit';
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { AppListItem } from '../ui/ListItem';
import { HIcon } from '../ui/HarmonyIcon';
import { ToastHelper } from '../ui/ToastHelper';
import { WebServiceManager } from '../service/WebServiceManager';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_M, HMOS_FONT_TITLE_S,
  HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_GAP_TEXT_V, HMOS_MARGIN_SIDE, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_CARD, HMOS_SCRIM_BASE, HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';

import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE, MD3_TOUCH_TARGET_MIN, switchSelectedColor, switchPointColor, switchStyleFor } from '../theme/ThemeTokens';
import { SemanticColors } from '../theme/SemanticColors';
import { FeedbackDialog } from '../ui/FeedbackDialog';

const EXIT_CONFIRM_SHEET_HEIGHT: number = 648;

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 沉浸顶栏试点开关：true = HdsNavigation 沉浸渐变顶栏，false = 普通 Navigation */
const USE_HDS_TOP_BAR: boolean = true;
/** 「我的」页内部的伪路由：菜单项是图标+文字，但赞助要弹浮层而不是跳页 */
const ROUTE_SPONSOR: string = 'SPONSOR';
/** 反馈同样是浮层（不是独立页）：不打断当前浏览上下文，关掉就回来 */
const ROUTE_FEEDBACK: string = 'FEEDBACK';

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

  /** HdsNavigation 顶栏所需导航栈（本页无子页跳转，仅作构造参数） */
  private navPathStack: NavPathStack = new NavPathStack();

  /** Web 服务：与 WebServicePage 读同一份进程级状态 */
  @State private webServiceOn: boolean = false;
  @State private webServiceAddress: string = '';
  @State private webServiceBusy: boolean = false;
  /** 退出二次确认 */
  @State private showExitConfirm: boolean = false;
  /**
   * 赞助浮层是否可见。
   *
   * ⚠️ 必须与 sponsorQr 分开：早前只用一个字段、拿 '' 同时表示「关闭」和「还没选渠道」，
   * 结果菜单点「赞助作者」传的就是 ''，弹窗条件 `sponsorQr.length > 0` 不成立，
   * 于是点了完全没反应 —— 用户实测报的就是这个。
   */
  @State private sponsorVisible: boolean = false;
  /** 选中的渠道：'wechat' / 'alipay'（打开时默认支付宝，用上面的分段 Tab 切换） */
  @State private sponsorQr: string = '';
  /** 反馈浮层是否可见 */
  @State private feedbackVisible: boolean = false;

  /* ── 返回键：本页是 @Component，拿不到 onBackPress，改由 MainTabsPage 代转 ──
   *
   * backGuard  = 1 表示本页有浮层开着（MainTabsPage 据此决定要不要吃掉返回键）
   * backRequest = 自增计数器，MainTabsPage 每吃一次返回键就 +1，本页收到就关最上层
   */
  @StorageLink('dcb:backGuard') private backGuard: number = 0;
  @StorageLink('dcb:backRequest') @Watch('onBackRequest') private backRequest: number = 0;

  /* ── 数据刷新：Tab 内页面拿不到 onPageShow 生命周期，靠数据总线驱动 ──
   *
   * 本页是 @Component，冻结在 MainTabsPage 的 TabContent 里：
   *   · aboutToAppear 只在首次创建时跑一次
   *   · 自己写的 onPageShow **框架永远不会调用**（那是 @Entry 页面才有的）
   *   · 切 Tab 时组件不重建，什么生命周期都不触发
   * 所以「重新可见」只能由 MainTabsPage 广播、这里订阅。
   */
  @Prop isActive: boolean = false;
  @StorageLink('dcb:tabRevisible') @Watch('onTabRevisible') private tabRevisibleVer: number = 0;
  /** 首次进入时 MainTabsPage 也会广播一次，那时本页 aboutToAppear 刚跑完，跳过 */
  private firstTabRevisible: boolean = true;

  private onTabRevisible(): void {
    if (this.firstTabRevisible) {
      this.firstTabRevisible = false;
      return;
    }
    if (this.isActive) {
      this.showAgain();
    }
  }

  /** 「重新可见」时要做的事（原来写在 onPageShow 里，但那个钩子对 @Component 无效） */
  private showAgain(): void {
    this.syncWebService();
  }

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

  /* ── 赞助（菜单项 → 浮层选渠道 → 点二维码放大） ── */

  /** 打开赞助浮层；channel 省略时默认支付宝（弹窗内可随时切换渠道） */
  private openSponsor(channel: string): void {
    this.sponsorVisible = true;
    this.sponsorQr = channel.length > 0 ? channel : 'alipay';
    this.syncBackGuard();
  }

  private closeSponsor(): void {
    this.sponsorVisible = false;
    this.sponsorQr = '';
    this.syncBackGuard();
  }

  /**
   * 把「本页有浮层打开」告诉 MainTabsPage。
   *
   * ⚠ 为什么需要这套广播：本页是 `@Component`（冻结在 MainTabsPage 的 TabContent 里），
   * **框架不会调用它的 onBackPress** —— 那是 @Entry 页面才有的钩子。真机实测：
   * 反馈浮层开着时按返回键，应用直接退到桌面（浮层还在屏幕上）。
   * 所以返回键由 MainTabsPage 统一接收，它看到 backGuard>0 就发一次 backRequest，
   * 本页 @Watch 收到后关掉最上层浮层。退出确认 / 赞助 / 反馈三个浮层共用这一套。
   */
  private syncBackGuard(): void {
    const open: boolean = this.showExitConfirm || this.sponsorVisible || this.feedbackVisible;
    this.backGuard = open ? 1 : 0;
  }

  /** 收到「返回键请求」：关掉最上层浮层（一次只关一层） */
  private onBackRequest(): void {
    if (this.showExitConfirm) {
      this.showExitConfirm = false;
    } else if (this.sponsorVisible) {
      this.closeSponsor();
      return;
    } else if (this.feedbackVisible) {
      this.feedbackVisible = false;
    } else {
      return;
    }
    this.syncBackGuard();
  }

  /** 打开反馈浮层（集中一处，顺带同步返回键守卫） */
  private openFeedback(): void {
    this.feedbackVisible = true;
    this.syncBackGuard();
  }

  private closeFeedback(): void {
    this.feedbackVisible = false;
    this.syncBackGuard();
  }

  /** 打开退出确认 */
  private openExitConfirm(): void {
    this.showExitConfirm = true;
    this.syncBackGuard();
  }

  private sponsorName(channel: string): string {
    return channel === 'wechat' ? '微信' : '支付宝';
  }

  private sponsorImage(channel: string): Resource {
    return channel === 'wechat' ? $r('app.media.sponsor_wechat') : $r('app.media.sponsor_alipay');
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

  /** 其它分区（应用图标→AI 对话→AI 设置→主题→阅读设置→语音设置→书签→阅读记录→缓存管理→文件管理→更多→关于→退出） */
  private otherItems(): MenuItem[] {
    return [
      this.mk('应用图标', '选择桌面与应用内显示图标（18 套方案）', 'image', 'pages/AppIconPage', true, true),
      this.mk('AI 对话', '', 'ai', 'pages/AiChatPage', true, true),
      this.mk('AI 设置', '服务商连接、模型名、提示词', 'settings', 'pages/AiSettingsPage', true, true),
      this.mk('主题', '配色与外观', 'settings', 'pages/CustomThemePage', true, true),
      this.mk('阅读设置', '字号、行距、背景、翻页动画', 'settings', 'pages/SettingsPage', true, true),
      this.mk('语音设置', '引擎 · 音色池 · 多角色 · BGM · 音效', 'settings', 'pages/VoiceSettingsPage', true, true),
      this.mk('书签', '', 'bookmark', 'pages/BookmarkPage', true, true),
      this.mk('阅读记录', '', 'history', 'pages/ReadRecordPage', true, true),
      this.mk('缓存管理', '', 'storage', 'pages/CacheManagePage', true, true),
      this.mk('文件管理', '', 'folder', 'pages/FileManagePage', true, true),
      this.mk('更多', '工具与调试入口', 'settings', 'pages/MorePage', true, true),
      this.mk('赞助作者', '请作者喝杯咖啡', 'star', ROUTE_SPONSOR, false, true),
      this.mk('反馈与建议', '问题反馈 • 环境信息 • 导出日志', 'info', ROUTE_FEEDBACK, false, false),
      this.mk('关于', '', 'info', 'pages/AboutPage', true, true),
      this.mk('退出', '', 'close', 'EXIT', false, false),
    ];
  }

  /**
   * 返回键：**本函数在 @Component 里不会被框架调用**，真正的入口是
   * MainTabsPage.onBackPress → dcb:backRequest → onBackRequest()。
   * 保留它只是为了「页面被当作独立页打开时」也能正确逐层关闭（行为与 onBackRequest 一致）。
   */
  onBackPress(): boolean {
    if (this.showExitConfirm || this.sponsorVisible || this.feedbackVisible) {
      this.onBackRequest();
      return true;
    }
    return false;
  }

  /** 五个主页面统一标题栏规格：TITLE_S / Medium / onSurface */
  @Builder
  navTitle() {
    // 图标 + 标题，并补左内边距与正文左缘对齐（详见 HomePage.navTitle 注释）
    Row({ space: 6 }) {
      HIcon({ name: 'person', iconSize: 22, color: this.colors.primary })
      Text('我的')
        .fontSize(HMOS_FONT_TITLE_M)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
    }
    .height('100%')
    .padding({ left: 16 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Stack() {
      if (USE_HDS_TOP_BAR) {
        // 照首页：HdsNavigation 全原生沉浸渐变顶栏（本页无菜单，只有标题）。
        HdsNavigation(this.navPathStack) {
          this.myBody()
        }
        .titleBar({
          style: {
            scrollEffectOpts: {
              enableScrollEffect: true,
              scrollEffectType: ScrollEffectType.IMMERSIVE_GRADIENT_BLUR,
              enableRefreshOffsetChange: true
            },
            systemMaterialEffect: {
              materialType: hdsMaterial.MaterialType.IMMERSIVE,
              materialLevel: hdsMaterial.MaterialLevel.EXQUISITE
            },
            originalStyle: {
              contentStyle: {
                titleStyle: {
                  mainTitleColor: this.colors.onSurface,
                  mainTitleShadowColor: SemanticColors.titleShadowHex(this.colors)
                }
              }
            },
            scrollEffectStyle: {
              contentStyle: {
                titleStyle: {
                  mainTitleColor: this.colors.onSurface,
                  mainTitleShadowColor: SemanticColors.titleShadowHex(this.colors)
                }
              }
            }
          },
          content: { title: { mainTitle: '我的' } }
        })
        .hideBackButton(true)
        .titleMode(HdsNavigationTitleMode.MINI)
        .mode(NavigationMode.Stack)
        .width('100%')
        .height('100%')
      } else {
        Navigation() {
          this.myBody()
        }
        .hideTitleBar(false)
        .title(this.navTitle, {
          systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
        })
        .hideBackButton(true)
        .titleMode(NavigationTitleMode.Mini)
        .mode(NavigationMode.Stack)
        .navBarWidth('100%')
      }

      if (this.showExitConfirm) {
        BottomSheet({
          show: true,
          title: '退出应用',
          sheetHeight: EXIT_CONFIRM_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.showExitConfirm = false;
          },
        }) {
          this.exitConfirmSheetContent()
        }
      }

      // 赞助浮层：渠道用分段 Tab 直接切换，进窗即显示二维码（不再先二选一）
      if (this.sponsorVisible) {
        this.sponsorOverlay()
      }

      // 反馈浮层（渠道复制 / 环境信息 / 导出日志）
      if (this.feedbackVisible) {
        FeedbackDialog({
          colors: this.colors,
          onClose: (): void => {
            this.closeFeedback();
          }
        })
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 「我的」页正文（HdsNavigation / 普通 Navigation 两条分支共用） */
  @Builder
  myBody() {
    Column() {

      Scroll() {
        Column() {
          // ── OPDS 书库入口（B1，只连用户自填目录，不内置公共书库） ──
          Column() {
            AppListItem({
              title: 'OPDS 书库',
              subtitle: '连接自己的 Calibre / OPDS 目录',
              iconText: '\u2630',
              showDivider: false,
              colors: this.colors,
              onItemClick: (): void => {
                this.go('pages/OpdsPage');
              }
            })
          }
          .width('100%')

          // ── WebDAV 书库入口（浏览自己的 WebDAV 网盘，下载导入并直接阅读） ──
          Column() {
            AppListItem({
              title: 'WebDAV 书库',
              subtitle: '连接自己的 WebDAV 网盘阅读书籍',
              iconText: '\u2601',
              showDivider: false,
              colors: this.colors,
              onItemClick: (): void => {
                this.go('pages/RemoteBookPage');
              }
            })
          }
          .width('100%')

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
                  .hoverEffect(HoverEffect.Highlight)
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
                  .hoverEffect(HoverEffect.Highlight)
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
        // 底部导航是 Stack 叠加层，Scroll 留出它 + 安全区的高度，最后一项不被盖住；
        // 顶部让出标题栏高度（HdsNavigation 覆盖式），否则首卡被压住。
        .padding({
          left: HMOS_MARGIN_SIDE,
          right: HMOS_MARGIN_SIDE,
          bottom: 88,
          top: USE_HDS_TOP_BAR ? HMOS_TITLE_BAR_HEIGHT + HMOS_GAP_CARD : 0
        })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.background)
  }

  /* ─────────── UI 片段 ─────────── */

  /** 列表右侧开关：包一层 Row 拦掉触摸冒泡，否则切开关会同时跳进 WebServicePage */
  @Builder
  webToggle() {
    Row() {
      Toggle({ type: ToggleType.Switch, isOn: this.webServiceOn })
        .selectedColor(switchSelectedColor(this.colors))
        .switchPointColor(switchPointColor(this.colors))
        .switchStyle(switchStyleFor(this.colors))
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
              this.openExitConfirm();
            } else if (it.route === ROUTE_SPONSOR) {
              this.openSponsor('');
            } else if (it.route === ROUTE_FEEDBACK) {
              this.openFeedback();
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

  /**
   * 赞助浮层（2026-12-08 重做，参考 tvbox-harmony 的赞助分区）。
   *
   * 与旧版的差异：
   *   · 旧版进来是「微信 / 支付宝」二选一按钮，选完才出二维码，想换渠道还得点
   *     「换一个渠道」退回上一步 —— 两次点击才看到另一张码，像个向导。
   *     现在改成**分段 Tab**：一张卡片里直接切换，二维码就地换。
   *   · 二维码恒放**白底容器**（#FFFFFF）：扫码器依赖白底黑码，深色主题下如果
   *     直接铺在 surface 上，边缘模块会被暗色吃掉，识别率明显下降（tvbox 实测结论）。
   *   · 底部说明写清「长按图片可保存」，比「扫码赞助」更有可操作性。
   */
  @Builder
  sponsorOverlay() {
    // 遮罩与卡片是 Stack 里的**兄弟节点**，点卡片不会串到遮罩的 onClick 上。
    // 不用 event.stopPropagation()：本机 ArkTS 的 ClickEvent 没有这个方法（编译报错）。
    Stack({ alignContent: Alignment.Center }) {
      // ① 遮罩：铺满全屏、垫在最底层，只负责「点空白处关闭」
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(Md3ColorScheme.withAlpha(HMOS_SCRIM_BASE, 0.6))
        .onClick((): void => {
          this.closeSponsor();
        })

      // ② 卡片：叠在遮罩之上，自身不挂 onClick
      Column() {
        Text('赞助作者')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
        Text('这个应用完全免费、无广告、也不联网收集你的数据')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 6 })
          .textAlign(TextAlign.Center)

        // 渠道分段：点一下就换码，不再退回「二选一」
        Row({ space: 8 }) {
          this.sponsorTab('支付宝', 'alipay')
          this.sponsorTab('微信', 'wechat')
        }
        .width('100%')
        .margin({ top: 16 })

        // 二维码底恒为白：扫码器依赖白底黑码，深色模式下也不能改成深底
        Column() {
          Image(this.sponsorImage(this.sponsorQr))
            .width(200)
            .interpolation(ImageInterpolation.High)
            .objectFit(ImageFit.Contain)
        }
        .width('100%')
        .padding(10)
        .backgroundColor(SemanticColors.qrBackgroundHex())
        .borderRadius(HMOS_RADIUS_CARD)
        .margin({ top: 12 })

        Text(`${this.sponsorName(this.sponsorQr)}扫一扫 · 长按图片可保存`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 10 })

        Text('关闭')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurfaceVariant)
          .textAlign(TextAlign.Center)
          .width('100%')
          .height(HMOS_TOUCH_TARGET_MIN)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .backgroundColor(this.colors.surfaceContainerLow)
          .margin({ top: 14 })
          .onClick((): void => {
            this.closeSponsor();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('86%')
      .constraintSize({ maxWidth: 420 })
      .padding(HMOS_GAP_CARD)
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(this.colors.surface)
      .alignItems(HorizontalAlign.Center)
    }
    .width('100%')
    .height('100%')
  }

  /**
   * 赞助渠道分段按钮。
   *
   * ⚠ @Builder 不能收函数参数（CONVENTIONS §0），所以用 channel 字符串判断选中态 ——
   * 字符串是值参数，父级重建时会跟着更新，和 ReaderPage 用序号分派是同一个道理。
   */
  @Builder
  sponsorTab(label: string, channel: string) {
    Text(label)
      .fontSize(HMOS_FONT_BODY_L)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.sponsorQr === channel ? this.colors.onPrimary : this.colors.primary)
      .textAlign(TextAlign.Center)
      .layoutWeight(1)
      // 第一梯队：热区补到 44vp 无障碍基线（原 38vp 偏小），圆角随之保持胶囊
      .height(MD3_TOUCH_TARGET_MIN)
      .borderRadius(MD3_TOUCH_TARGET_MIN / 2)
      .backgroundColor(this.sponsorQr === channel
        ? this.colors.primary
        : Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
      .onClick((): void => {
        this.sponsorQr = channel;
      })
      .hoverEffect(HoverEffect.Highlight)
  }
  /* ── exitConfirmSheetContent（系统半模态承载：遮罩/动画/关闭/材质/安全区由框架负责）── */
  @Builder
  exitConfirmSheetContent() {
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
          this.syncBackGuard();
        })
        .hoverEffect(HoverEffect.Highlight)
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
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
  }
}
