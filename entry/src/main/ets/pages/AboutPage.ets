/**
 * 关于页（我的 → 其它 → 关于）。
 *
 * 对照 legado-with-MD3 上游：
 *   app/src/main/java/io/legado/app/ui/about/AboutActivity.kt（路由 MainRouteAbout）
 *   以及 MainRouteThirdPartyLicenses（第三方许可）
 *
 * 内容：应用标识 / 版本（运行时从 bundleManager 取，不硬编码）/ 许可协议 /
 * 开源上游致谢 / 第三方组件清单 / 免责声明。
 *
 * 为什么版本不用常量：`bundleManager.getBundleInfoForSelfSync()` 读的是真实安装包信息，
 * 打包改版本号后无需改代码，也不会出现「界面版本与实际包不一致」。
 */
import { TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { HIcon } from '../ui/HarmonyIcon';
import { router } from '@kit.ArkUI';
import { bundleManager, common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { ToastHelper } from '../ui/ToastHelper';
import { FileUtils } from '../utils/FileUtils';
import { flush, logDir } from '../service/AppLogger';
import { allReleaseNotes, releaseNotesFor } from '../utils/ReleaseNotes';
import { showTextDialog } from '../utils/LaunchNotice';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M,
  HMOS_FONT_TITLE_M, HMOS_FONT_TITLE_S, HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_MARGIN_SIDE,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD, HMOS_RADIUS_TAG, HMOS_SCRIM_BASE,
  HMOS_SCRIM_TEXT_PRIMARY, HMOS_SCRIM_TEXT_SECONDARY, HMOS_SCRIM_TEXT_TERTIARY,
  HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';

import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { AppButton, APP_BTN_LG, APP_BTN_SECONDARY } from '../ui/AppButton';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 赞助二维码放大后的边长（vp）；720×1080 的原图按宽度铺满、高度自适应 */
const SPONSOR_QR_WIDTH: number = 260;
/** 赞助浮层遮罩不透明度 */
const SPONSOR_SCRIM: number = 0.82;
/** 赞助渠道标识 */
const SPONSOR_WECHAT: string = 'wechat';
const SPONSOR_ALIPAY: string = 'alipay';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 一行「标签 : 值」 */
class InfoLine {
  label: string = '';
  value: string = '';

  constructor(label: string, value: string) {
    this.label = label;
    this.value = value;
  }
}

@Entry
@Component
struct AboutPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private versionName: string = '—';
  @State private versionCode: string = '—';
  @State private bundleName: string = '—';

  /**
   * 当前放大的赞助二维码（'' = 未打开）。
   * 用字符串而不是 boolean：两个渠道共用一个浮层，省一份重复 UI。
   */
  @State private sponsorQr: string = '';

  /** 首次显示紧跟 aboutToAppear，跳过一次，避免开页查两遍库 */
  private firstShowHandled: boolean = false;

  /**
   * 从子页返回时刷新。本页是 @Entry 页面，这个钩子由框架调用;
   * 缺了它就是「在子页改完数据，返回看到的还是旧列表」。
   * 这里调用的方法与 aboutToAppear 里是同一个，行为一致。
   */
  onPageShow(): void {
    if (!this.firstShowHandled) {
      this.firstShowHandled = true;
      return;
    }
    this.loadBundleInfo();
  }

  aboutToAppear(): void {
    this.loadBundleInfo();
  }

  /** 从安装包读取真实版本（不硬编码） */
  private loadBundleInfo(): void {
    try {
      const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      this.versionName = info.versionName;
      this.versionCode = `${info.versionCode}`;
      this.bundleName = info.name;
    } catch (e) {
      const err = e as BusinessError;
      this.versionName = '读取失败';
      this.versionCode = err.message;
      this.bundleName = '读取失败';
    }
  }

  private infoLines(): InfoLine[] {
    return [
      new InfoLine('应用名称', '阅读（HarmonyOS 重写版）'),
      new InfoLine('包名', this.bundleName),
      new InfoLine('版本', `${this.versionName} (${this.versionCode})`),
      new InfoLine('上游项目', 'legado（GPL-3.0）'),
      new InfoLine('上游分支', 'HapeLee/legado-with-MD3'),
      new InfoLine('本工程仓库', 'Wyf841015/legado-harmony'),
      new InfoLine('本工程许可', 'GPL-3.0（继承上游）'),
    ];
  }

  /** 第三方组件（本体依赖，如实登记） */
  private thirdParty(): InfoLine[] {
    return [
      new InfoLine('ArkTS / ArkUI', 'HarmonyOS 系统组件'),
      new InfoLine('关系型数据库', '@kit.ArkData relationalStore'),
      new InfoLine('偏好存储', '@kit.ArkData preferences'),
      new InfoLine('网络', '@kit.NetworkKit http'),
      new InfoLine('WebView', '@kit.ArkWeb'),
      new InfoLine('语音合成', '@kit.CoreSpeechKit'),
      // 以下两项是真正的第三方开源组件，许可证义务见仓库 NOTICE.md
      new InfoLine('mbed TLS 3.6.2', 'Apache-2.0 OR GPL-2.0+'),
      new InfoLine('Material Icons', 'Apache-2.0'),
      // 本地书解析：全部自研，未引入任何第三方解析库（详见 NOTICE.md §2.3）
      new InfoLine('本地书格式解析', '自研：TXT / EPUB / MOBI / PDF / UMD / CBZ / FB2'),
      new InfoLine('PDF 光栅化', '鸿蒙系统 PDF Kit（非第三方库，不随应用分发）'),
    ];
  }

  /** 免责声明（阅读器类应用必备） */
  private disclaimer(): string {
    return '本应用仅提供阅读与内容管理能力，不提供、不存储、不分发任何书籍内容。'
      + '书源与订阅源由用户自行导入，内容版权归原作者与发布方所有。'
      + '请勿用于侵犯著作权或传播违法内容的用途。';
  }

  /** 浏览器打开链接（对齐上游 OpenUrl） */
  /** 赞助渠道中文名 */
  private sponsorName(channel: string): string {
    return channel === SPONSOR_WECHAT ? '微信' : '支付宝';
  }

  /** 赞助二维码图片资源 */
  private sponsorImage(channel: string): Resource {
    return channel === SPONSOR_WECHAT
      ? $r('app.media.sponsor_wechat')
      : $r('app.media.sponsor_alipay');
  }

  private openSponsor(channel: string): void {
    this.sponsorQr = channel;
  }

  private closeSponsor(): void {
    this.sponsorQr = '';
  }

  private openUrl(url: string): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    ctx.startAbility({
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: url
    }).catch((e: Error): void => {
      ToastHelper.short(`打开浏览器失败：${e.message}`);
    });
  }

  /**
   * 保存应用日志（对齐上游 AboutIntent.SaveLog）。
   * 走 DocumentViewPicker 让用户自己选落点；日志本体在 filesDir/logs，
   * 详细日志默认关闭，没开过时如实提示而不是给一个空文件。
   */
  private async saveLog(): Promise<void> {
    try {
      await flush();
      const dir: string = logDir();
      if (dir.length === 0) {
        ToastHelper.short('日志目录不可用');
        return;
      }
      const names: string[] = ['app.log', 'app.1.log', 'app.2.log', 'app.3.log'];
      const chunks: string[] = [];
      for (let i = 0; i < names.length; i++) {
        const path: string = FileUtils.getPath(dir, [names[i]]);
        if (!await FileUtils.exist(path)) {
          continue;
        }
        chunks.push(`===== ${names[i]} =====\n${await FileUtils.readText(path, 'utf-8')}`);
      }
      if (chunks.length === 0) {
        ToastHelper.short('还没有日志：请先在设置里打开「详细日志」');
        return;
      }
      const opts = new picker.DocumentSaveOptions();
      opts.newFileNames = [`legado_log_${Date.now()}.txt`];
      const pickerView = new picker.DocumentViewPicker(getContext(this));
      const uris: string[] = await pickerView.save(opts);
      if (uris.length === 0) {
        return;
      }
      const file = fs.openSync(uris[0],
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, chunks.join('\n\n'));
      fs.closeSync(file);
      ToastHelper.short('日志已保存');
    } catch (raw) {
      ToastHelper.short(`保存日志失败：${raw instanceof Error ? raw.message : `${raw}`}`);
    }
  }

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
    // 外层 Stack 只为承载赞助二维码浮层（浮层要盖住整个页面）
    Stack() {
    Navigation() {
      Column() {

        Scroll() {
          Column() {
            // ── 图标 + 名称 + 版本 ──
            Column() {
              Column() {
                HIcon({ name: 'doc_text', iconSize: 48, color: this.colors.onPrimary })
              }
              .width(72)
              .height(72)
              .borderRadius(HMOS_RADIUS_BUTTON)
              .backgroundColor(this.colors.primary)
              .justifyContent(FlexAlign.Center)

              Text('阅读')
                .fontSize(HMOS_FONT_TITLE_M)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.colors.onSurface)
                .margin({ top: 12 })
              Text(`版本 ${this.versionName}`)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .margin({ top: 4 })
            }
            .width('100%')
            .padding({ top: 24, bottom: 24 })
            .alignItems(HorizontalAlign.Center)

            // ── 基本信息 ──
            this.card('基本信息', this.infoLines())

            // ── 版本说明 ──
            Column() {
              Text('版本说明')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ bottom: 8 })
              Row() {
                Text('当前版本更新说明')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.onSurface)
                  .layoutWeight(1)
                HIcon({ name: 'right', iconSize: 16, color: this.colors.onSurfaceVariant })
              }
              .width('100%')
              .height(HMOS_TOUCH_TARGET_MIN)
              .alignItems(VerticalAlign.Center)
              .accessibilityDescription('查看当前版本更新说明')
              .onClick((): void => {
                showTextDialog(this.getUIContext(), `版本更新 ${this.versionName}`,
                  releaseNotesFor(this.versionName));
              })
              .hoverEffect(HoverEffect.Highlight)
              Row() {
                Text('全部版本更新说明')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.onSurface)
                  .layoutWeight(1)
                HIcon({ name: 'right', iconSize: 16, color: this.colors.onSurfaceVariant })
              }
              .width('100%')
              .height(HMOS_TOUCH_TARGET_MIN)
              .alignItems(VerticalAlign.Center)
              .accessibilityDescription('查看全部版本更新说明')
              .onClick((): void => {
                showTextDialog(this.getUIContext(), '更新说明（全部版本）', allReleaseNotes(), true);
              })
              .hoverEffect(HoverEffect.Highlight)
            }
            .width('100%')
            .padding(HMOS_GAP_CARD)
            .margin({ top: HMOS_GAP_CARD })
            .borderRadius(HMOS_RADIUS_CARD)
            .backgroundColor(this.colors.surfaceContainerLow)

            // ── 第三方组件 ──
            this.card('开源与第三方组件', this.thirdParty())

            // ── 诊断（崩溃报告入口）──
            Column() {
              Text('诊断')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ bottom: 8 })
              Row() {
                Text('崩溃报告')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.onSurface)
                  .layoutWeight(1)
                Text('查看')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.primary)
                HIcon({ name: 'right', iconSize: 16, color: this.colors.onSurfaceVariant })
                  .margin({ left: 4 })
              }
              .width('100%')
              .height(HMOS_TOUCH_TARGET_MIN)
              .alignItems(VerticalAlign.Center)
              .onClick((): void => {
                router.pushUrl({ url: 'pages/CrashReportPage' }).catch((raw: Error): void => {
                  console.error('[AboutPage] 打开崩溃报告失败: ' + raw.message);
                });
              })
              .hoverEffect(HoverEffect.Highlight)
              Text('崩溃时会在本机留一份记录，方便排查；只存本机，不上报')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ top: 2 })
              Row() {
                Text('保存日志')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.onSurface)
                  .layoutWeight(1)
                Text('导出')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.primary)
                HIcon({ name: 'right', iconSize: 16, color: this.colors.onSurfaceVariant })
                  .margin({ left: 4 })
              }
              .width('100%')
              .height(HMOS_TOUCH_TARGET_MIN)
              .alignItems(VerticalAlign.Center)
              .margin({ top: 4 })
              .onClick((): void => {
                this.saveLog().catch((): void => {
                  ToastHelper.short('保存日志失败');
                });
              })
              .hoverEffect(HoverEffect.Highlight)
              Text('把应用日志导出到你选择的位置；详细日志需在设置里开启')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ top: 2 })
            }
            .width('100%')
            .padding(HMOS_GAP_CARD)
            .margin({ top: HMOS_GAP_CARD })
            .borderRadius(HMOS_RADIUS_CARD)
            .backgroundColor(this.colors.surfaceContainerLow)

            // ── 赞助作者 ──
            Column() {
              Text('赞助作者')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ bottom: 8 })
              Text('这个应用完全免费、无广告、也不联网收集你的数据。'
                + '如果它帮你省了时间，可以请作者喝杯咖啡。')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .lineHeight(20)
              Row({ space: 10 }) {
                this.sponsorButton(SPONSOR_WECHAT)
                this.sponsorButton(SPONSOR_ALIPAY)
              }
              .width('100%')
              .margin({ top: 12 })
            }
            .width('100%')
            .padding(HMOS_GAP_CARD)
            .margin({ top: HMOS_GAP_CARD })
            .borderRadius(HMOS_RADIUS_CARD)
            .backgroundColor(this.colors.surfaceContainerLow)

            // ── 致谢 ──
            Column() {
              Text('致谢')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ bottom: 8 })
              Text('本工程是 legado 的 HarmonyOS 重写实现，全部界面结构与菜单组织均对照上游源码逐项迁移。'
                + '感谢 legado 原作者与社区贡献者，以及 HapeLee/legado-with-MD3 的 MD3 设计实现。')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .lineHeight(20)
              // 上游 AboutScreen 的 OpenUrl 入口：项目主页 / GPL 许可（浏览器打开）
              Text('项目主页 · legado')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.primary)
                .width('100%')
                .margin({ top: 10 })
                .onClick((): void => {
                  this.openUrl('https://github.com/gedoor/legado');
                })
                .hoverEffect(HoverEffect.Highlight)
              // 上游主页与「本工程」分开列：读者容易把 gedoor/legado 当成这个 App 的仓库，
              // 反馈到上游去。这里明确给出本工程地址。
              Text('本工程仓库 · legado-harmony')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.primary)
                .width('100%')
                .margin({ top: 6 })
                .onClick((): void => {
                  this.openUrl('https://github.com/Wyf841015/legado-harmony');
                })
                .hoverEffect(HoverEffect.Highlight)
              Text('开源许可 · GPL-3.0')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.primary)
                .width('100%')
                .margin({ top: 6 })
                .onClick((): void => {
                  this.openUrl('https://www.gnu.org/licenses/gpl-3.0.html');
                })
                .hoverEffect(HoverEffect.Highlight)
            }
            .width('100%')
            .padding(HMOS_GAP_CARD)
            .margin({ top: HMOS_GAP_CARD })
            .borderRadius(HMOS_RADIUS_CARD)
            .backgroundColor(this.colors.surfaceContainerLow)

            // ── 免责声明 ──
            Column() {
              Text('免责声明')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ bottom: 8 })
              Text(this.disclaimer())
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .lineHeight(20)
            }
            .width('100%')
            .padding(HMOS_GAP_CARD)
            .margin({ top: HMOS_GAP_CARD })
            .borderRadius(HMOS_RADIUS_CARD)
            .backgroundColor(this.colors.surfaceContainerLow)

            Blank().height(HMOS_GAP_SECTION)
          }
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: HMOS_GAP_SECTION })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title('关于', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')

    // ── 赞助二维码浮层：铺满全屏，点击任意处关闭 ──
    if (this.sponsorQr.length > 0) {
      Column() {
        Text(`${this.sponsorName(this.sponsorQr)}扫码赞助`)
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(HMOS_SCRIM_TEXT_PRIMARY)
        Image(this.sponsorImage(this.sponsorQr))
          .width(SPONSOR_QR_WIDTH)
          .interpolation(ImageInterpolation.High)
          .borderRadius(HMOS_RADIUS_CARD)
          .margin({ top: 20 })
        Text('长按二维码识别，或截图后用对应 App 扫码')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(HMOS_SCRIM_TEXT_SECONDARY)
          .margin({ top: 16 })
        Text('点击任意处关闭')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(HMOS_SCRIM_TEXT_TERTIARY)
          .margin({ top: 6 })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .backgroundColor(Md3ColorScheme.withAlpha(HMOS_SCRIM_BASE, SPONSOR_SCRIM))
      .onClick((): void => {
        this.closeSponsor();
      })
    }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  sponsorButton(channel: string) {
    AppButton({
      label: this.sponsorName(channel),
      colors: this.colors,
      variant: APP_BTN_SECONDARY,
      sizeTier: APP_BTN_LG,
      fill: true,
      compact: true,
      onTap: (): void => {
        this.openSponsor(channel);
      }
    })
  }


  @Builder
  card(title: string, lines: InfoLine[]) {
    Column() {
      Text(title)
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 8 })
      ForEach(lines, (line: InfoLine) => {
        Row() {
          Text(line.label)
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurfaceVariant)
            .layoutWeight(1)
          Text(line.value)
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .textAlign(TextAlign.End)
            .layoutWeight(2)
        }
        .width('100%')
        .height(HMOS_TOUCH_TARGET_MIN)
        .alignItems(VerticalAlign.Center)
      }, (line: InfoLine) => line.label)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }
}
