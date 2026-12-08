/**
 * 反馈浮层（我的 → 反馈与建议）。
 *
 * 设计参考 tvbox-harmony 的「反馈与交流」分区（entry/src/main/ets/pages/SettingsPage.ets）：
 *   · 反馈渠道逐行列出、点一行就复制，不要求用户先跳浏览器；
 *   · 二维码/链接类信息一律「复制优先」，因为鸿蒙上没有统一的开放平台跳转协议，
 *     直接 startAbility 打浏览器在部分精简系统上会静默失败（点了没反应最伤体验）。
 *
 * 本工程与 tvbox 的关系：
 *   · 渠道沿用 tvbox 的那一套（QQ 群 / 邮箱 / GitHub Issues），群号与邮箱与 tvbox 项目
 *     完全一致 —— 同一个作者维护，用户在两个 App 里看到同一组联系方式，不会困惑；
 *   · 额外补了两条 tvbox 没有的实用项：
 *       ① 复制环境信息（版本 / 机型 / 系统，省得用户自己找）
 *       ② 导出日志（关于页那套 flush + logDir + DocumentViewPicker，复用同一实现）
 *   · 环境信息由安装包与系统实时读取（bundleManager / deviceInfo），不硬编码版本号，
 *     否则反馈里写的版本和实际装的永远对不上。
 *
 * 用法（放进页面最外层 Stack 的最后一层）：
 *   if (this.feedbackVisible) { FeedbackDialog({ colors: this.colors, onClose: () => { ... } }) }
 */
import { bundleManager } from '@kit.AbilityKit';
import { deviceInfo, pasteboard } from '@kit.BasicServicesKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { HIcon } from './HarmonyIcon';
import { ToastHelper } from './ToastHelper';
import { FileUtils } from '../utils/FileUtils';
import { flush, logDir } from '../service/AppLogger';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import {
  HMOS_FONT_BODY_L, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_S,
  HMOS_GAP_CARD, HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD, HMOS_SCRIM_BASE, HMOS_TOUCH_TARGET_MIN
} from '../theme/HmosTokens';

/** 问题与建议的唯一受理入口（与 AboutPage 的「本工程仓库」同一地址） */
export const ISSUES_URL: string = 'https://github.com/Wyf841015/legado-harmony/issues';
/** 仓库主页（Issues 入口找不到时的兜底） */
export const REPO_URL: string = 'https://github.com/Wyf841015/legado-harmony';
/**
 * QQ 群与邮箱：与 tvbox-harmony 项目（同一作者）使用同一套联系方式
 * （tvbox 的 entry/src/main/ets/pages/SettingsPage.ets 里 QQ_GROUP / MAIL）。
 * 改号只需改这两处。
 */
export const QQ_GROUP: string = '745565752';
export const MAIL: string = 'wyf1015@qq.com';

/** 渠道行序号（@Builder 不能收函数，靠序号分派） */
const CH_QQ: number = 0;
const CH_MAIL: number = 1;
const CH_ISSUES: number = 2;
const CH_ENV: number = 3;
const CH_LOG: number = 4;

/** 遮罩不透明度：与 MyPage 的退出/赞助浮层保持一致 */
const SCRIM_OPACITY: number = 0.6;

function defaultColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>('appColorScheme');
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Component
export struct FeedbackDialog {
  /** 主题色板：由页面传入（@Prop 才会跟着主题切换重建） */
  @Prop colors: Md3ColorScheme = defaultColors();
  /** 关闭回调：遮罩点击 / 关闭按钮都走这里，组件不自己持有可见性 */
  onClose: () => void = () => {
  };

  /**
   * 环境信息（首次渲染时算一次）。
   *
   * 不做成 @State 反复计算：bundleManager.getBundleInfoForSelfSync 是同步 IPC，
   * 放在 build 路径里每帧都调一次会拖慢浮层动画。
   */
  @State private envText: string = '';

  aboutToAppear(): void {
    this.envText = this.buildEnvText();
  }

  /** 版本 / 机型 / 系统版本 —— 反馈里最常缺、又最影响定位的三项 */
  private buildEnvText(): string {
    let version: string = '未知版本';
    try {
      const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      version = `${info.versionName} (${info.versionCode})`;
    } catch (e) {
      console.warn('[Feedback] 读版本失败: ' + `${e}`);
    }
    let model: string = '未知机型';
    let os: string = '未知系统';
    try {
      model = `${deviceInfo.productModel}`;
      os = `${deviceInfo.osFullName}`;
    } catch (e) {
      console.warn('[Feedback] 读设备信息失败: ' + `${e}`);
    }
    return `应用版本：${version}\n机型：${model}\n系统：${os}`;
  }

  private copy(text: string, tip: string): void {
    pasteboard.getSystemPasteboard()
      .setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text))
      .then((): void => {
        ToastHelper.short(tip);
      })
      .catch((raw: ESObject): void => {
        console.error('[Feedback] 复制失败: ' + `${raw}`);
        ToastHelper.short('复制失败');
      });
  }

  /**
   * 导出日志。
   *
   * 与 AboutPage.saveLog 同一套做法（flush → logDir → 四个滚动日志 → DocumentViewPicker），
   * 不抽公共函数是为了不把 picker 依赖塞进 AboutPage 之外的地方 —— 两处都只有十几行，
   * 且提示文案不同（这里要说清「导完请附在反馈里」）。
   */
  private async exportLog(): Promise<void> {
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
      const head: string = `===== 环境信息 =====\n${this.envText}\n\n`;
      const opts = new picker.DocumentSaveOptions();
      opts.newFileNames = [`legado_log_${Date.now()}.txt`];
      const pickerView = new picker.DocumentViewPicker(getContext(this));
      const uris: string[] = await pickerView.save(opts);
      if (uris.length === 0) {
        return;
      }
      const file = fs.openSync(uris[0],
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, head + chunks.join('\n\n'));
      fs.closeSync(file);
      ToastHelper.short('日志已保存，请附在反馈里');
    } catch (raw) {
      ToastHelper.short(`导出日志失败：${raw instanceof Error ? raw.message : `${raw}`}`);
    }
  }

  private onChannel(id: number): void {
    if (id === CH_QQ) {
      this.copy(QQ_GROUP, `群号 ${QQ_GROUP} 已复制，去 QQ 粘贴搜索`);
    } else if (id === CH_MAIL) {
      this.copy(MAIL, `邮箱 ${MAIL} 已复制`);
    } else if (id === CH_ISSUES) {
      this.copy(ISSUES_URL, '反馈地址已复制，粘贴到浏览器即可提交');
    } else if (id === CH_ENV) {
      this.copy(this.envText, '环境信息已复制');
    } else {
      this.exportLog().catch((e: Error) => {
        ToastHelper.short(`导出日志失败：${e.message}`);
      });
    }
  }

  /** 渠道行：图标 + 标题/说明 + 右侧动作文字 */
  @Builder
  channelRow(id: number, icon: string, title: string, desc: string, action: string) {
    Row({ space: 12 }) {
      Stack() {
        HIcon({ name: icon, iconSize: 20, color: this.colors.primary })
      }
      .width(24)
      .height(24)
      Column({ space: 2 }) {
        Text(title)
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
        Text(desc)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Text(action)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.primary)
    }
    .width('100%')
    .constraintSize({ minHeight: HMOS_TOUCH_TARGET_MIN + 8 })
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .borderRadius(HMOS_RADIUS_BUTTON)
    .backgroundColor(this.colors.surfaceContainerLow)
    .clickEffect({ level: ClickEffectLevel.LIGHT })
    .onClick((): void => {
      this.onChannel(id);
    })
  }

  build() {
    // 遮罩与卡片是 Stack 里的兄弟节点：点卡片不会串到遮罩的 onClick 上
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(Md3ColorScheme.withAlpha(HMOS_SCRIM_BASE, SCRIM_OPACITY))
        .onClick((): void => {
          this.onClose();
        })

      Column() {
        Text('反馈与建议')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
        Text('遇到问题或者有想法，用下面任一种方式都行')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 6 })
          .textAlign(TextAlign.Center)

        Column({ space: 8 }) {
          this.channelRow(CH_QQ, 'person', 'QQ 群', `${QQ_GROUP}（点一下复制群号）`, '复制')
          this.channelRow(CH_MAIL, 'mail', '邮箱', MAIL, '复制')
          this.channelRow(CH_ISSUES, 'info', 'GitHub Issues', '问题与建议的公开受理入口', '复制地址')
          this.channelRow(CH_ENV, 'share', '复制环境信息', this.envText.replace(/\n/g, ' · '), '复制')
          this.channelRow(CH_LOG, 'storage', '导出日志', '日志里带上环境信息，定位快很多', '导出')
        }
        .width('100%')
        .margin({ top: 16 })

        Text('提交时请写清：现象 + 复现步骤 + 环境信息（或日志），'
          + '只有「打不开」三个字的反馈没法定位')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .lineHeight(18)
          .margin({ top: 12 })

        Text('关闭')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.primary)
          .textAlign(TextAlign.Center)
          .width('100%')
          .height(HMOS_TOUCH_TARGET_MIN)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
          .margin({ top: 16 })
          .onClick((): void => {
            this.onClose();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('88%')
      .constraintSize({ maxWidth: 420 })
      .padding(HMOS_GAP_CARD)
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(this.colors.surface)
      .alignItems(HorizontalAlign.Center)
    }
    .width('100%')
    .height('100%')
  }
}