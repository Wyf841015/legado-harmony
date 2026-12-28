import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { ResourceColorTokens } from '../theme/ResourceColorTokens';
/**
 * 崩溃报告页（上游 ui/about/CrashReportScreen.kt）。
 *
 * 上游是一个 Activity：崩溃时由 CrashHandler 带文件名启动，显示全文 + 复制 + 重启。
 * 本工程做成**可在设置里随时打开**的列表页：
 *   · 崩溃过 → 列出记录（时间 / 摘要 / 大小），点开看全文
 *   · 没崩溃过 → 明确说明「没有崩溃记录」，而不是空白页
 *
 * 为什么做成列表而不是崩溃时弹页：鸿蒙的 errorManager 回调里弹页会把用户从
 * 正在做的事里拽出来；而且崩溃后立刻弹页容易二次崩溃。留档 + 让用户主动查看更稳。
 */
import { router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { CrashRecord, formatSize, clipboardText } from '../core/CrashLog';
import {
  listRecords, readCrash, removeCrash, clearAll, crashDir, isCrashRecordingEnabled
} from '../service/CrashRecorder';
import { HIcon } from '../ui/HarmonyIcon';
import { ToastHelper } from '../ui/ToastHelper';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_MARGIN_SIDE,
  HMOS_RADIUS_CARD, HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';

@Entry
@Component
struct CrashReportPage {
@StorageLink('appColorScheme') private colors: Md3ColorScheme = ThemeTokens.current();
  @State private records: CrashRecord[] = [];
  @State private loading: boolean = true;
  @State private detailName: string = '';
  @State private detailText: string = '';
  @State private summaryText: string = '';
  @State private recordingEnabled: boolean = true;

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
    this.reload();
  }

  aboutToAppear(): void {
    this.recordingEnabled = isCrashRecordingEnabled();
    this.reload();
  }

  private async reload(): Promise<void> {
    this.loading = true;
    try {
      this.records = await listRecords();
      let bytes: number = 0;
      for (let i = 0; i < this.records.length; i++) {
        bytes += this.records[i].bytes;
      }
      this.summaryText = this.records.length === 0
        ? '没有崩溃记录'
        : `${this.records.length} 条记录 · ${formatSize(bytes)}`;
    } catch (raw) {
      const err = raw as Error;
      this.summaryText = `读取失败：${err.message}`;
      this.records = [];
    } finally {
      this.loading = false;
    }
  }

  private async openDetail(record: CrashRecord): Promise<void> {
    this.detailName = record.fileName;
    this.detailText = await readCrash(record.fileName);
    if (this.detailText.length === 0) {
      this.detailText = '（读取失败：文件可能已被删除）';
    }
  }

  private copyDetail(): void {
    if (this.detailText.length === 0) {
      return;
    }
    const found: CrashRecord = this.records.find((r: CrashRecord): boolean =>
      r.fileName === this.detailName) ?? new CrashRecord(this.detailName);
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN,
        clipboardText(found, this.detailText));
      pasteboard.getSystemPasteboard().setData(data).then((): void => {
        ToastHelper.short('已复制到剪贴板');
      }).catch((raw: Error): void => {
        ToastHelper.short(`复制失败：${raw.message}`);
      });
    } catch (raw) {
      const err = raw as Error;
      ToastHelper.short(`复制失败：${err.message}`);
    }
  }

  private confirmDelete(fileName: string): void {
    AlertDialog.show({
      title: '删除这条记录',
      message: fileName,
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: {
        value: '删除',
        fontColor: ThemeTokens.current().error,
        action: (): void => {
          this.doDelete(fileName);
        }
      }
    });
  }

  private async doDelete(fileName: string): Promise<void> {
    const ok: boolean = await removeCrash(fileName);
    if (this.detailName === fileName) {
      this.detailName = '';
      this.detailText = '';
    }
    ToastHelper.short(ok ? '已删除' : '删除失败');
    await this.reload();
  }

  private confirmClearAll(): void {
    AlertDialog.show({
      title: '清空全部崩溃记录',
      message: `将删除 ${this.records.length} 条记录`,
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: {
        value: '清空',
        fontColor: ThemeTokens.current().error,
        action: (): void => {
          this.doClearAll();
        }
      }
    });
  }

  private async doClearAll(): Promise<void> {
    const n: number = await clearAll();
    this.detailName = '';
    this.detailText = '';
    ToastHelper.short(`已清空 ${n} 条`);
    await this.reload();
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Column() {
      // 标题栏
      Row() {
        Button({ type: ButtonType.Circle }) {
          HIcon({ name: 'back', iconSize: 22, color: this.colors.onSurface })
        }
        .width(HMOS_TOUCH_TARGET_MIN).height(HMOS_TOUCH_TARGET_MIN)
        .backgroundColor(Color.Transparent)
        .accessibilityDescription('返回上一页')
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .onClick((): void => { router.back(); })

        Text('崩溃报告').fontSize(20).fontWeight(FontWeight.Bold)
          .fontColor(ResourceColorTokens.font_primary(this.colors))
        Blank()
        if (this.records.length > 0) {
          Text('清空')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(ResourceColorTokens.danger(this.colors))
            .height(40)
            .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .padding({ left: 8, right: 8 })
            .onClick((): void => {
              this.confirmClearAll();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
      }
      .width('100%').height(HMOS_TITLE_BAR_HEIGHT)
      .padding({ left: 8, right: HMOS_MARGIN_SIDE })
      .backgroundColor(ResourceColorTokens.comp_background_primary(this.colors))
      .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))

      if (!this.recordingEnabled) {
        Text('「禁用崩溃上报」已开启：新的崩溃不会被记录（已有记录仍可查看）')
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(ResourceColorTokens.warning(this.colors))
          .width('100%')
          .padding({ left: 16, right: 16, top: 8, bottom: 4 })
      }

      Text(this.summaryText)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(ResourceColorTokens.text3(this.colors))
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 8 })

      if (this.detailName.length > 0) {
        // 详情视图
        Column() {
          Row() {
            Text(this.detailName)
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(ResourceColorTokens.text2(this.colors))
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text('复制')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(ResourceColorTokens.brand(this.colors))
              .height(32)
              .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .padding({ left: 8, right: 8 })
              .onClick((): void => {
                this.copyDetail();
              })
              .hoverEffect(HoverEffect.Highlight)
            Text('返回列表')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(ResourceColorTokens.text3(this.colors))
              .height(32)
              .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .padding({ left: 8, right: 8 })
              .onClick((): void => {
                this.detailName = '';
                this.detailText = '';
              })
              .hoverEffect(HoverEffect.Highlight)
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 6 })

          Scroll() {
            Text(this.detailText)
              .fontSize(HMOS_FONT_BODY_S)
              .fontFamily('monospace')
              .fontColor(ResourceColorTokens.text1(this.colors))
              .width('100%')
              .padding(16)
              .copyOption(CopyOptions.LocalDevice)
          }
          .layoutWeight(1)
          .width('100%')
        }
        .width('100%')
        .layoutWeight(1)
      } else if (this.loading) {
        Column() {
          LoadingProgress().width(28).height(28)
          Text('读取中…').fontSize(HMOS_FONT_BODY_M).fontColor(ResourceColorTokens.text3(this.colors)).margin({ top: 8 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.records.length === 0) {
        Column() {
          HIcon({ name: 'check', iconSize: 40, color: ResourceColorTokens.text3(this.colors) })
          Text('没有崩溃记录')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(ResourceColorTokens.text2(this.colors))
            .margin({ top: 10 })
          Text('应用崩溃时会在这里留一份记录，方便排查；只存本机，不上报')
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(ResourceColorTokens.text3(this.colors))
            .textAlign(TextAlign.Center)
            .margin({ top: 6 })
            .padding({ left: 32, right: 32 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 8 }) {
          ForEach(this.records, (record: CrashRecord) => {
            ListItem() {
              Row() {
                Column() {
                  Text(record.displayReason())
                    .fontSize(HMOS_FONT_BODY_M)
                    .fontColor(ResourceColorTokens.text1(this.colors))
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                  Text(`${record.timeText()} · ${formatSize(record.bytes)}`)
                    .fontSize(HMOS_FONT_BODY_S)
                    .fontColor(ResourceColorTokens.text3(this.colors))
                    .margin({ top: 4 })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                Text('删除')
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(ResourceColorTokens.danger(this.colors))
                  .height(36)
                  .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .padding({ left: 8, right: 8 })
                  .onClick((): void => {
                    this.confirmDelete(record.fileName);
                  })
                  .hoverEffect(HoverEffect.Highlight)
              }
              .width('100%')
              .padding(12)
              .backgroundColor(ResourceColorTokens.card_bg(this.colors))
              .borderRadius(HMOS_RADIUS_CARD)
              .onClick((): void => {
                this.openDetail(record);
              })
              .hoverEffect(HoverEffect.Highlight)
            }
          }, (record: CrashRecord) => record.fileName)
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16 })

        // 目录位置说明：用户要取证时需要知道文件在哪
        Text(`记录目录：${crashDir().length > 0 ? crashDir() : '（沙箱未就绪）'}`)
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(ResourceColorTokens.text3(this.colors))
          .width('100%')
          .padding({ left: 16, right: 16, top: 6, bottom: 10 })
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ResourceColorTokens.comp_background_primary(this.colors))
    .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
  }
}
