/**
 * 下载管理页 —— 下载队列的监控与控制（状态 / 进度 / 暂停 / 取消 / 并发 / 失败续传）。
 *
 * 迁移自 legado: ui/download/DownloadActivity.kt + model/download/BookDownload.kt
 * （GPL-3.0）。所有换算/钳制/续传决策在 viewmodel/DownloadViewModel.ets（可被
 * .compiler 真检查 + Node 转译断言）；本文件只做绑定与转发。
 *
 * 范围约定（诚实标注）：本页是「下载控制台」，不提供从书架发起下载的入口——
 * legado 上游的下载入口在书详情页（缓存整本 / 缓存未读），本工程书详情页接线后
 * 由那里调用 BookDownloader.start()。若没有进行中的任务也没有注入章节，
 * 本页只读快照（UI 显示空闲 + 说明文案），不会静默失败。
 *
 * 危险操作约定：取消下载必须二次确认（AppDialog destructive）。
 */

import { HIcon } from '../ui/HarmonyIcon';
import { DownloadViewModel, sharedDownloader } from '../viewmodel/DownloadViewModel';
import { ToastHelper } from '../ui/ToastHelper';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { MD3_RADIUS_LARGE, MD3_TOUCH_TARGET_MIN } from '../theme/ThemeTokens';
import { router } from '@kit.ArkUI';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_SUBTITLE_L,
  HMOS_MARGIN_SIDE, HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD, HMOS_TITLE_BAR_HEIGHT,
  HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';


@Entry
@Component
struct DownloadPage {
  @State private vm: DownloadViewModel = new DownloadViewModel(sharedDownloader());

  /** 取消下载二次确认（Stack 遮罩自绘） */
  @State private showCancelConfirm: boolean = false;

  aboutToAppear(): void {
    this.vm.refresh();
  }

  /** 从书详情/其它页返回时刷新下载进度（P1：之前只在 aboutToAppear 刷一次，
   *  下载中 percent/stateLabel 停在同一帧） */
  onPageShow(): void {
    this.vm.refresh();
  }

  private doResumeFailed(): void {
    if (this.vm.bookUrl.length === 0) {
      ToastHelper.short('没有可续传的任务，请先在书详情页发起下载');
      return;
    }
    this.vm.retryFailed(this.vm.bookUrl);
    ToastHelper.short(this.vm.toastText.length > 0 ? this.vm.toastText : '续传已开始');
  }

  private doTogglePause(): void {
    if (this.vm.downloaderPaused()) {
      this.vm.resume();
    } else {
      this.vm.pause();
    }
    ToastHelper.short(this.vm.toastText.length > 0 ? this.vm.toastText : '已切换');
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  /**
   * 返回键：逐层关闭自绘弹窗，都关完了才交还系统。
   *
   * 自绘 Overlay 不进系统弹窗栈，不拦截的话按返回会直接退出当前页，
   * 用户看着像「取消了」，其实页面已经退了 —— 这是 33 个有弹窗的页面共同的坑。
   */
  onBackPress(): boolean {
    if (this.showCancelConfirm) {
      this.showCancelConfirm = false;
      return true;
    }
    return false;
  }

  build() {
    Stack() {
      Column() {
      // ── 标题栏 ──
      Row() {
        // 返回：规范「非一级页面必须有明确返回」；热区 44vp（视觉字形更小）
        Row() {
          HIcon({ name: 'back', iconSize: 24, color: $r('app.color.font_primary') })
        }
        .width(MD3_TOUCH_TARGET_MIN).height(MD3_TOUCH_TARGET_MIN)
        .justifyContent(FlexAlign.Center)
        .accessibilityDescription('返回上一页')
        .onClick((): void => { router.back(); })

        Text('下载管理').fontSize(20).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.font_primary'))
        Blank()
        Text(this.vm.stateLabel).fontSize(HMOS_FONT_BODY_M).fontColor($r('app.color.font_emphasize'))
      }
      .width('100%').height(HMOS_TITLE_BAR_HEIGHT).padding({ left: 8, right: HMOS_MARGIN_SIDE })
      // 沉浸光感（HarmonyOS 7）：顶部悬浮组件 ULTRA_THIN；不支持的设备自动回落到 backgroundColor
      .backgroundColor($r('app.color.comp_background_primary'))
      .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))

      if (this.vm.errorText.length > 0) {
        Text(this.vm.errorText).fontSize(HMOS_FONT_BODY_M).fontColor($r('app.color.danger'))
          .width('100%').padding({ left: 16, right: 16, bottom: 8 })
      }

      Scroll() {
        Column() {
          // ── 状态卡 ──
          Column() {
            if (this.vm.bookName.length > 0) {
              Text(this.vm.bookName).fontSize(HMOS_FONT_BODY_L).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text1'))
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            } else {
              Text('暂无下载任务').fontSize(HMOS_FONT_BODY_L).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text2'))
            }
            Text(this.vm.progressText).fontSize(HMOS_FONT_BODY_M).fontColor($r('app.color.text3'))
              .margin({ top: 6 })
            Progress({ value: this.vm.percent, total: 100, type: ProgressType.Linear })
              .width('100%').margin({ top: 10 })
              .color($r('app.color.brand'))
              .backgroundColor($r('app.color.fill'))
            Row() {
              Text(`成功 ${this.vm.success}`).fontSize(HMOS_FONT_BODY_S).fontColor($r('app.color.text3'))
              Text(`跳过 ${this.vm.skipped}`).fontSize(HMOS_FONT_BODY_S).fontColor($r('app.color.text3'))
                .margin({ left: 12 })
              Text(`失败 ${this.vm.failed}`).fontSize(HMOS_FONT_BODY_S)
                .fontColor(this.vm.failed > 0 ? $r('app.color.danger') : $r('app.color.text3'))
                .margin({ left: 12 })
              Blank()
              Text(`并发 ${this.vm.concurrency} · 在飞 ${this.vm.running}`)
                .fontSize(HMOS_FONT_BODY_S).fontColor($r('app.color.text3'))
            }.width('100%').margin({ top: 8 })

            if (this.vm.lastError.length > 0) {
              Text(this.vm.lastError).fontSize(HMOS_FONT_BODY_S).fontColor($r('app.color.warn'))
                .maxLines(2).margin({ top: 6 })
            }
            if (this.vm.failedIndices.length > 0) {
              Text(`失败章节：${this.vm.failedText}`).fontSize(HMOS_FONT_BODY_S)
                .fontColor($r('app.color.danger')).margin({ top: 6 })
            }
          }
          .width('100%').padding(16)
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(HMOS_RADIUS_CARD)

          // ── 控制行 ──
          Row({ space: 8 }) {
            Button(this.vm.pausedLabel(), { type: ButtonType.Normal })
              .height(44).layoutWeight(1).borderRadius(HMOS_RADIUS_BUTTON)
              .backgroundColor($r('app.color.fill'))
              .fontColor($r('app.color.text1'))
              .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
              .onClick((): void => { this.doTogglePause(); })
            Button('续传失败', { type: ButtonType.Normal })
              .height(44).layoutWeight(1).borderRadius(HMOS_RADIUS_BUTTON)
              .backgroundColor($r('app.color.fill'))
              .fontColor($r('app.color.text1'))
              .enabled(this.vm.failedIndices.length > 0 || this.vm.failed > 0)
              .opacity(this.vm.failedIndices.length > 0 || this.vm.failed > 0 ? 1 : 0.4)
              .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
              .onClick((): void => { this.doResumeFailed(); })
            Button('取消下载', { type: ButtonType.Normal })
              .height(44).layoutWeight(1).borderRadius(HMOS_RADIUS_BUTTON)
              .backgroundColor($r('app.color.warn_bg'))
              .fontColor($r('app.color.warn'))
              .enabled(this.vm.stateLabel === '下载中' || this.vm.stateLabel === '已暂停')
              .opacity(this.vm.stateLabel === '下载中' || this.vm.stateLabel === '已暂停' ? 1 : 0.4)
              .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
              .onClick((): void => { this.systemConfirmDialog(); })
          }
          .width('100%').margin({ top: 12 })

          // ── 失败记录清理 ──
          if (this.vm.failedIndices.length > 0 && this.vm.bookUrl.length > 0) {
            Row() {
              Text('清除失败记录（不影响已缓存章节）')
                .fontSize(HMOS_FONT_BODY_M).fontColor($r('app.color.text2'))
              Blank()
              Button('清除').height(36).fontSize(HMOS_FONT_BODY_M)
              .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .backgroundColor($r('app.color.fill'))
                .fontColor($r('app.color.text2'))
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .onClick((): void => {
                  this.vm.clearFailed(this.vm.bookUrl);
                  ToastHelper.short(this.vm.toastText.length > 0 ? this.vm.toastText : '已清除');
                })
            }
            .width('100%').padding(12).margin({ top: 12 })
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(HMOS_RADIUS_CARD)
          }

          // ── 并发设置 ──
          Column() {
            Row() {
              Text('同时下载章节数').fontSize(HMOS_FONT_BODY_L).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text1'))
              Blank()
              Text(String(this.vm.concurrency)).fontSize(HMOS_FONT_BODY_L)
                .fontColor($r('app.color.brand'))
            }.width('100%')
            Slider({ value: this.vm.concurrency, min: 1, max: 16, step: 1 })
              .width('100%').margin({ top: 8 })
              .selectedColor($r('app.color.brand'))
              .onChange((value: number, mode: SliderChangeMode) => {
                if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                  this.vm.setConcurrency(value);
                  ToastHelper.short(`并发数已设为 ${this.vm.concurrency}`);
                }
              })
            Text('并发过高可能触发书源限流或封禁').fontSize(HMOS_FONT_BODY_S)
              .fontColor($r('app.color.text3')).margin({ top: 4 })
          }
          .width('100%').padding(16).margin({ top: 12 })
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(HMOS_RADIUS_CARD)

          // ── 说明 ──
          Text('发起下载：在书详情页选择「缓存整本」或「缓存未读」。失败章节会记录序号，本页可一键续传。')
            .fontSize(HMOS_FONT_BODY_S).fontColor($r('app.color.text3'))
            .width('100%').margin({ top: 16 }).lineHeight(18)
        }
        .width('100%').padding({ left: 16, right: 16, bottom: 24 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      }
      .width('100%').height('100%')
      .backgroundColor($r('app.color.page_bg'))
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })

      // ── 取消下载二次确认（遮罩层） ──
      if (this.showCancelConfirm) {
        this.confirmCancelOverlay();
      }
    }
    .width('100%').height('100%')
  }

  /** 确认弹窗（页面内 Stack 遮罩；真机接 SDK 后可换 AppDialog） */
  /** 二次确认：系统 AlertDialog（替代页面自绘遮罩） */
  private systemConfirmDialog(): void {
    AlertDialog.show({
      title: '取消下载',
      message: '将取消剩余章节的下载（已完成的章节缓存保留）。',
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '取消下载',
        fontColor: Color.Red,
        action: () => {
          this.vm.cancel();
          ToastHelper.short(this.vm.toastText.length > 0 ? this.vm.toastText : '已取消');
        }
      }
    });
  }


  @Builder
  confirmCancelOverlay() {
    Column() {
      Column() {
        Text('取消下载').fontSize(HMOS_FONT_SUBTITLE_L).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text1')).margin({ bottom: 8 })
        Text('将取消剩余章节的下载（已完成的章节缓存保留）。')
          .fontSize(HMOS_FONT_BODY_M).fontColor($r('app.color.text2')).margin({ bottom: 16 })
        Row() {
          Text('继续下载')
            .fontSize(HMOS_FONT_BODY_L).fontColor($r('app.color.brand'))
            .height(MD3_TOUCH_TARGET_MIN).layoutWeight(1)
            .textAlign(TextAlign.Center)
            .backgroundColor($r('app.color.fill'))
            .borderRadius(MD3_TOUCH_TARGET_MIN / 2)
            .onClick((): void => { this.showCancelConfirm = false; })
          Text('取消下载')
            .fontSize(HMOS_FONT_BODY_L).fontColor($r('app.color.danger'))
            .height(MD3_TOUCH_TARGET_MIN).layoutWeight(1)
            .textAlign(TextAlign.Center)
            .backgroundColor($r('app.color.warn_bg'))
            .borderRadius(MD3_TOUCH_TARGET_MIN / 2)
            .margin({ left: 12 })
            .onClick((): void => {
              this.showCancelConfirm = false;
              this.vm.cancel();
              ToastHelper.short(this.vm.toastText.length > 0 ? this.vm.toastText : '已取消');
            })
        }.width('100%')
      }
      .width('82%').padding(24)
      .backgroundColor($r('app.color.card_bg'))
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%').height('100%')
    .backgroundColor($r('app.color.scrim'))
    .justifyContent(FlexAlign.Center)
    .onClick((): void => { this.showCancelConfirm = false; })
  }
}
