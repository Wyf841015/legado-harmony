/**
 * 同步管理页：统一配置本地分布式 KV、WebDAV 快照同步与 KOSync 协议。
 *
 * 能力边界在页面上如实说明，不把三种后端包装成等价：
 *   · 本地协同：进度 + 划线，限同账号鸿蒙设备；
 *   · WebDAV：进度 + 划线 + 设备清单，复用备份页账号，独立 sync/ 子目录；
 *   · KOSync：仅阅读百分比（标准 /syncs/progress/{document} 端点），不支持划线。
 */
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { Md3ColorScheme, ThemeTokens,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_S,
  HMOS_GAP_CARD, HMOS_MARGIN_SIDE, HMOS_RADIUS_CARD, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { ToastHelper } from '../ui/ToastHelper';
import { AppPrefs } from '../utils/AppPrefs';
import { SyncBackend, SyncConfig, SyncDevice, SyncDirection, SyncOutcome,
  ConflictPolicy } from '../sync/SyncTypes';
import {
  loadSyncConfig, saveSyncConfig, loadSyncStatus, testSyncConnection, listSyncDevices,
  sync
} from '../sync/SyncManager';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const BACKEND_LABELS: string[] = ['本地协同', 'WebDAV', 'KOSync'];
const POLICY_LABELS: string[] = ['最新优先', '本地优先', '远端优先'];

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

function backendOf(which: number): SyncBackend {
  return which === 1 ? SyncBackend.WEBDAV
    : which === 2 ? SyncBackend.KOSYNC : SyncBackend.LOCAL_KV;
}

function policyOf(which: number): ConflictPolicy {
  return which === 1 ? ConflictPolicy.LOCAL
    : which === 2 ? ConflictPolicy.REMOTE : ConflictPolicy.NEWEST;
}

@Entry
@Component
struct SyncPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  @StorageProp(BP_WIDTH) private winWidth: number = 360;
  @State private cfg: SyncConfig = {
    backend: SyncBackend.LOCAL_KV, autoSync: false, policy: ConflictPolicy.NEWEST,
    deviceId: '', deviceName: '', kosyncBaseUrl: '', kosyncApiKey: ''
  };
  @State private devices: SyncDevice[] = [];
  @State private status: SyncOutcome | null = null;
  @State private kosyncUrl: string = '';
  @State private kosyncKey: string = '';
  @State private deviceName: string = '';
  @State private davReady: boolean = false;
  @State private busy: boolean = false;

  aboutToAppear(): void {
    this.reload();
  }

  private async reload(): Promise<void> {
    const ctx: common.Context = getContext(this) as common.Context;
    this.cfg = await loadSyncConfig(ctx);
    this.kosyncUrl = this.cfg.kosyncBaseUrl;
    this.kosyncKey = this.cfg.kosyncApiKey;
    this.deviceName = this.cfg.deviceName;
    this.status = await loadSyncStatus(ctx);
    this.devices = await listSyncDevices(ctx);
    this.davReady = await this.checkDavReady(ctx);
  }

  private async checkDavReady(ctx: common.Context): Promise<boolean> {
    const url: string = await AppPrefs.getString(ctx, 'webdavBaseUrl', '');
    const user: string = await AppPrefs.getString(ctx, 'webdavUsername', '');
    const pwd: string = await AppPrefs.getString(ctx, 'webdavPassword', '');
    return url.length > 0 && user.length > 0 && pwd.length > 0;
  }

  private async selectBackend(which: number): Promise<void> {
    this.cfg.backend = backendOf(which);
    await this.persistConfig();
  }

  private async selectPolicy(which: number): Promise<void> {
    this.cfg.policy = policyOf(which);
    await this.persistConfig();
  }

  private async toggleAuto(on: boolean): Promise<void> {
    this.cfg.autoSync = on;
    await this.persistConfig();
  }

  private async persistConfig(): Promise<void> {
    const ctx: common.Context = getContext(this) as common.Context;
    this.cfg.kosyncBaseUrl = this.kosyncUrl;
    this.cfg.kosyncApiKey = this.kosyncKey;
    this.cfg.deviceName = this.deviceName;
    await saveSyncConfig(ctx, this.cfg);
    this.cfg = await loadSyncConfig(ctx);
    this.devices = await listSyncDevices(ctx);
  }

  private async runSync(direction: SyncDirection): Promise<void> {
    if (this.busy) {
      return;
    }
    if (this.cfg.backend === SyncBackend.WEBDAV && !this.davReady) {
      ToastHelper.short('请先在「备份与恢复」中填写 WebDAV 账号');
      return;
    }
    if (this.cfg.backend === SyncBackend.KOSYNC
      && (this.kosyncUrl.trim().length === 0 || this.kosyncKey.trim().length === 0)) {
      ToastHelper.short('请先填写 KOSync 服务地址与 API Key');
      return;
    }
    this.busy = true;
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      await this.persistConfig();
      const out: SyncOutcome = await sync(ctx, direction, false);
      this.status = out;
      this.devices = await listSyncDevices(ctx);
      ToastHelper.short(out.message.length > 0 ? out.message : (out.ok ? '同步完成' : '同步失败'));
    } catch (e) {
      ToastHelper.short('同步异常：' + String(e));
    } finally {
      this.busy = false;
    }
  }

  private async testConnection(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      await this.persistConfig();
      const ok: boolean = await testSyncConnection(getContext(this) as common.Context);
      ToastHelper.short(ok ? '连接正常' : '连接失败，请检查配置');
    } finally {
      this.busy = false;
    }
  }

  private isChipActive(which: number): boolean {
    return which < 10
      ? this.cfg.backend === backendOf(which)
      : this.cfg.policy === policyOf(which - 10);
  }

  @Builder
  chipRow(label: string, which: number) {
    Text(label)
      .fontSize(HMOS_FONT_BODY_S)
      .fontColor(this.isChipActive(which) ? this.colors.onPrimary : this.colors.onSurfaceVariant)
      .backgroundColor(this.isChipActive(which) ? this.colors.primary : this.colors.surfaceContainerHigh)
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .borderRadius(HMOS_RADIUS_CARD)
      .height(HMOS_TOUCH_TARGET_MIN)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
      .accessibilityDescription(label)
      .onClick((): void => {
        if (which < 10) {
          this.selectBackend(which);
        } else {
          this.selectPolicy(which - 10);
        }
      })
  }

  @Builder
  deviceRow(d: SyncDevice) {
    Column({ space: 4 }) {
      Row() {
        Text(d.name.length > 0 ? d.name : d.id)
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (d.id === this.cfg.deviceId) {
          Text('本机')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.primary)
            .margin({ left: 8 })
        }
      }
      .width('100%')
      Text(`${d.platform} · ${d.lastSyncAt > 0 ? new Date(d.lastSyncAt).toLocaleString() : '未记录时间'}`
        + `${d.lastChapter >= 0 ? ` · 第 ${d.lastChapter + 1} 章` : ''}`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
    }
    .width('100%')
    .padding(12)
    .backgroundColor(this.colors.surfaceContainerLow)
    .borderRadius(HMOS_RADIUS_CARD)
    .margin({ bottom: 8 })
  }

  @Builder
  actionButton(label: string, which: number) {
    Button(label)
      .fontSize(HMOS_FONT_BODY_S)
      .fontColor(which === 0 ? this.colors.onPrimary : this.colors.onSurface)
      .backgroundColor(which === 0 ? this.colors.primary : this.colors.surfaceContainerHigh)
      .layoutWeight(1)
      .height(HMOS_TOUCH_TARGET_MIN)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
      .enabled(!this.busy)
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => {
        if (which === 0) {
          this.runSync(SyncDirection.BOTH);
        } else if (which === 1) {
          this.runSync(SyncDirection.PUSH);
        } else if (which === 2) {
          this.runSync(SyncDirection.PULL);
        } else {
          this.testConnection();
        }
      })
  }

  build() {
    Navigation() {
      Scroll() {
        Column({ space: 12 }) {
          Text('选择同步方式后，阅读进度与划线快照可在多设备间流转。本地分布式 KV 始终作为落地缓存，'
            + '远端不可用时自动降级，不影响阅读。')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')

          Column({ space: 10 }) {
            Text('同步后端')
              .fontSize(HMOS_FONT_TITLE_S)
              .fontColor(this.colors.onSurface)
              .width('100%')
            Row({ space: 8 }) {
              ForEach(BACKEND_LABELS, (label: string, i: number) => {
                this.chipRow(label, i)
              }, (label: string) => label)
            }
            .width('100%')
            if (this.cfg.backend === SyncBackend.LOCAL_KV) {
              Text('通过鸿蒙分布式 KV 在同账号设备间同步进度与划线，无需额外账号。')
                .fontSize(HMOS_FONT_CAPTION_M).fontColor(this.colors.onSurfaceVariant)
            } else if (this.cfg.backend === SyncBackend.WEBDAV) {
              Text(this.davReady
                ? '复用「备份与恢复」中的 WebDAV 账号；同步文件独立存放在 sync/ 子目录，不覆盖全量备份。'
                : '尚未配置 WebDAV 账号，请先到「备份与恢复」填写服务地址、账号与密码。')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.davReady ? this.colors.onSurfaceVariant : this.colors.error)
              Row({ space: 8 }) {
                Button('前往备份设置')
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.primary)
                  .backgroundColor(this.colors.surfaceContainerHigh)
                  .height(HMOS_TOUCH_TARGET_MIN - 8)
                  .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                  .onClick((): void => { router.pushUrl({ url: 'pages/BackupPage' }); })
              }
            } else {
              Text('兼容 KOSync 标准协议，仅同步阅读百分比（不含章节内偏移与划线），'
                + '书籍标识采用书名+作者的 MD5。')
                .fontSize(HMOS_FONT_CAPTION_M).fontColor(this.colors.onSurfaceVariant)
              Column({ space: 8 }) {
                TextInput({ text: this.kosyncUrl, placeholder: 'https://your-kosync-server' })
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.colors.onSurface)
                  .backgroundColor(this.colors.surfaceContainerLow)
                  .height(HMOS_TOUCH_TARGET_MIN)
                  .onChange((v: string): void => { this.kosyncUrl = v; })
                TextInput({ text: this.kosyncKey, placeholder: 'API Key' })
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.colors.onSurface)
                  .backgroundColor(this.colors.surfaceContainerLow)
                  .height(HMOS_TOUCH_TARGET_MIN)
                  .onChange((v: string): void => { this.kosyncKey = v; })
              }
              .width('100%')
            }
          }
          .width('100%')
          .padding(HMOS_GAP_CARD)
          .backgroundColor(this.colors.surfaceContainerLow)
          .borderRadius(HMOS_RADIUS_CARD)

          Column({ space: 10 }) {
            Row() {
              Column({ space: 4 }) {
                Text('自动同步')
                  .fontSize(HMOS_FONT_TITLE_S)
                  .fontColor(this.colors.onSurface)
                Text('阅读进度变化时后台节流上传（30 秒窗口）')
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
              }
              .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.cfg.autoSync })
                .selectedColor(switchSelectedColor(this.colors))
                .switchPointColor(switchPointColor(this.colors))
                .switchStyle(switchStyleFor(this.colors))
                .onChange((on: boolean): void => { this.toggleAuto(on); })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            Divider().color(this.colors.outlineVariant)
            Text('冲突策略')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onSurface)
              .width('100%')
            Row({ space: 8 }) {
              ForEach(POLICY_LABELS, (label: string, i: number) => {
                this.chipRow(label, i + 10)
              }, (label: string) => label)
            }
            .width('100%')
            TextInput({ text: this.deviceName, placeholder: '本机设备名称' })
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(this.colors.onSurface)
              .backgroundColor(this.colors.surfaceContainerHigh)
              .height(HMOS_TOUCH_TARGET_MIN)
              .width('100%')
              .onChange((v: string): void => { this.deviceName = v; })
              .onBlur((): void => { this.persistConfig(); })
          }
          .width('100%')
          .padding(HMOS_GAP_CARD)
          .backgroundColor(this.colors.surfaceContainerLow)
          .borderRadius(HMOS_RADIUS_CARD)

          Column({ space: 8 }) {
            Row({ space: 8 }) {
              this.actionButton('立即同步', 0)
              this.actionButton('仅上传', 1)
            }
            .width('100%')
            Row({ space: 8 }) {
              this.actionButton('仅下载', 2)
              this.actionButton('测试连接', 3)
            }
            .width('100%')
            if (this.status !== null) {
              Text(`最近结果：${this.status.message}`)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.status.ok ? this.colors.primary : this.colors.error)
                .width('100%')
              if (this.status.at > 0) {
                Text(`时间：${new Date(this.status.at).toLocaleString()}`)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .width('100%')
              }
            }
          }
          .width('100%')

          Column({ space: 8 }) {
            Text(`已记录设备（${this.devices.length}）`)
              .fontSize(HMOS_FONT_TITLE_S)
              .fontColor(this.colors.onSurface)
              .width('100%')
            ForEach(this.devices, (d: SyncDevice) => {
              this.deviceRow(d)
            }, (d: SyncDevice) => d.id)
          }
          .width('100%')
          .padding({ bottom: 24 })
        }
      }
      .width('100%')
      .height('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title('同步管理', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
