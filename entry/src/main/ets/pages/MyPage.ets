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
import { AppListItem } from '../ui/ListItem';
import { HIcon } from '../ui/HarmonyIcon';
import { ToastHelper } from '../ui/ToastHelper';
import { WebServiceManager } from '../service/WebServiceManager';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_M, HMOS_FONT_TITLE_S,
  HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_GAP_TEXT_V, HMOS_MARGIN_SIDE, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_CARD, HMOS_SCRIM_BASE, HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';

import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 「我的」页内部的伪路由：菜单项是图标+文字，但赞助要弹浮层而不是跳页 */
const ROUTE_SPONSOR: string = 'SPONSOR';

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
  /**
   * 赞助浮层是否可见。
   *
   * ⚠️ 必须与 sponsorQr 分开：早前只用一个字段、拿 '' 同时表示「关闭」和「还没选渠道」，
   * 结果菜单点「赞助作者」传的就是 ''，弹窗条件 `sponsorQr.length > 0` 不成立，
   * 于是点了完全没反应 —— 用户实测报的就是这个。
   */
  @State private sponsorVisible: boolean = false;
  /** 选中的渠道：'' = 还在二选一，'wechat' / 'alipay' = 显示对应二维码 */
  @State private sponsorQr: string = '';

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

  /** 打开赞助浮层；channel 传 '' 表示先让用户二选一 */
  private openSponsor(channel: string): void {
    this.sponsorVisible = true;
    this.sponsorQr = channel;
  }

  private closeSponsor(): void {
    this.sponsorVisible = false;
    this.sponsorQr = '';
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

  /** 其它分区（AI 对话→主题→设置→书签→阅读记录→缓存管理→文件管理→更多→关于→退出） */
  private otherItems(): MenuItem[] {
    return [
      this.mk('AI 对话', '', 'ai', 'pages/AiChatPage', true, true),
      this.mk('AI 设置', '服务商连接、模型名、提示词', 'settings', 'pages/AiSettingsPage', true, true),
      this.mk('主题', '配色与外观', 'settings', 'pages/CustomThemePage', true, true),
      this.mk('阅读设置', '字号、行距、背景、翻页动画', 'settings', 'pages/SettingsPage', true, true),
      this.mk('书签', '', 'bookmark', 'pages/BookmarkPage', true, true),
      this.mk('阅读记录', '', 'history', 'pages/ReadRecordPage', true, true),
      this.mk('缓存管理', '', 'storage', 'pages/CacheManagePage', true, true),
      this.mk('文件管理', '', 'folder', 'pages/FileManagePage', true, true),
      this.mk('更多', '工具与调试入口', 'settings', 'pages/MorePage', true, true),
      this.mk('赞助作者', '请作者喝杯咖啡', 'star', ROUTE_SPONSOR, false, false),
      this.mk('关于', '', 'info', 'pages/AboutPage', true, true),
      this.mk('退出', '', 'close', 'EXIT', false, false),
    ];
  }

  /**
   * 返回键：逐层关闭自绘弹窗，都关完了才交还系统。
   *
   * 自绘 Overlay 不进系统弹窗栈，不拦截的话按返回会直接退出当前页，
   * 用户看着像「取消了」，其实页面已经退了 —— 这是 33 个有弹窗的页面共同的坑。
   */
  onBackPress(): boolean {
    if (this.showExitConfirm) {
      this.showExitConfirm = false;
      return true;
    }
    if (this.sponsorVisible) {
      this.sponsorVisible = false;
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
      Navigation() {
        Column() {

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
      }
      .hideTitleBar(false)
      .title(this.navTitle, {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .hideBackButton(true)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.showExitConfirm) {
        this.exitConfirmOverlay()
      }

      // 赞助浮层：未选渠道时先出「微信 / 支付宝」二选一；选了就出对应二维码
      if (this.sponsorVisible) {
        this.sponsorOverlay()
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
            } else if (it.route === ROUTE_SPONSOR) {
              this.openSponsor('');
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

        if (this.sponsorQr.length === 0) {
          // 还没选渠道：二选一
          Row({ space: 12 }) {
            Text('微信')
              .fontSize(HMOS_FONT_BODY_L)
              .fontColor(this.colors.onPrimary)
              .textAlign(TextAlign.Center)
              .layoutWeight(1)
              .height(HMOS_TOUCH_TARGET_MIN)
              .borderRadius(HMOS_RADIUS_BUTTON)
              .backgroundColor(this.colors.primary)
              .onClick((): void => {
                this.openSponsor('wechat');
              })
              .hoverEffect(HoverEffect.Highlight)
            Text('支付宝')
              .fontSize(HMOS_FONT_BODY_L)
              .fontColor(this.colors.primary)
              .textAlign(TextAlign.Center)
              .layoutWeight(1)
              .height(HMOS_TOUCH_TARGET_MIN)
              .borderRadius(HMOS_RADIUS_BUTTON)
              .border({ width: 1, color: this.colors.primary })
              .onClick((): void => {
                this.openSponsor('alipay');
              })
              .hoverEffect(HoverEffect.Highlight)
          }
          .width('100%')
          .margin({ top: 20 })
        } else {
          // 已选渠道：显示二维码
          Image(this.sponsorImage(this.sponsorQr))
            .width(220)
            .interpolation(ImageInterpolation.High)
            .borderRadius(HMOS_RADIUS_CARD)
            .margin({ top: 16 })
          Text(`${this.sponsorName(this.sponsorQr)}扫码赞助`)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ top: 10 })
          Text('长按二维码识别，或截图后用对应 App 扫码')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ top: 4 })
        }

        Row() {
          if (this.sponsorQr.length > 0) {
            Text('换一个渠道')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.primary)
              .textAlign(TextAlign.Center)
              .layoutWeight(1)
              .height(HMOS_TOUCH_TARGET_MIN)
              .onClick((): void => {
                this.sponsorQr = '';
              })
              .hoverEffect(HoverEffect.Highlight)
          }
          Text('关闭')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onSurfaceVariant)
            .textAlign(TextAlign.Center)
            .layoutWeight(1)
            .height(HMOS_TOUCH_TARGET_MIN)
            .onClick((): void => {
              this.closeSponsor();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .margin({ top: 12 })
      }
      .width('86%')
      .padding(HMOS_GAP_CARD)
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(this.colors.surface)
      .alignItems(HorizontalAlign.Center)
    }
    .width('100%')
    .height('100%')
  }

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
