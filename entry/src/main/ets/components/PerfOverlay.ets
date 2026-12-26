/**
 * 性能浮层（实验室设置 `lab.showPerfOverlay`）。
 *
 * 在页面右上角显示「估算帧率 / 页面停留 / 刷新率」。
 * 帧率用定时器采样窗口内的 tick 数估算（UI 线程越忙，回调越少），不是 GPU 精确帧率，
 * 但足以在真机上发现"掉帧"级别的卡顿——这是本工程不引入 hiTraceMeter 依赖的务实做法。
 *
 * 刷新率取系统 display.refreshRate（真实值），供对比参考。
 * 组件自身读设置开关：关闭时 build 出空占位，零开销。
 */
import { display } from '@kit.ArkUI';
import { SettingsBridge, KEY_SHOW_PERF_OVERLAY } from '../utils/SettingsBridge';
import {
  HMOS_FONT_CAPTION_M, HMOS_RADIUS_TAG
} from '../theme/HmosTokens';
import { ThemeTokens } from '../theme/ThemeTokens';
import { SemanticColors } from '../theme/SemanticColors';

/** 采样窗口（ms） */
const SAMPLE_WINDOW_MS: number = 1000;
/** 定时器间隔（ms）：16ms ≈ 60fps 的一帧 */
const TICK_MS: number = 16;
/** 刷新率上限（异常值时兜底） */
const MAX_REFRESH: number = 240;

@Component
export struct PerfOverlay {
  @State private fps: number = 0;
  @State private elapsedSec: number = 0;
  private refreshRate: number = 0;
  private tickCount: number = 0;
  private windowStart: number = 0;
  private startAt: number = 0;
  private timerId: number = -1;
  private overlayOn: boolean = false;

  aboutToAppear(): void {
    this.overlayOn = SettingsBridge.bool(KEY_SHOW_PERF_OVERLAY, false);
    if (!this.overlayOn) {
      return;
    }
    this.startAt = Date.now();
    this.windowStart = this.startAt;
    try {
      const d: display.Display = display.getDefaultDisplaySync();
      this.refreshRate = d.refreshRate > 0 && d.refreshRate <= MAX_REFRESH ? d.refreshRate : 60;
    } catch (e) {
      this.refreshRate = 0;
    }
    // 用 setInterval 近似采样：每秒统计 tick 次数，换算成"估算帧率"
    this.timerId = setInterval((): void => {
      const now: number = Date.now();
      this.tickCount++;
      this.elapsedSec = Math.floor((now - this.startAt) / 1000);
      if (now - this.windowStart >= SAMPLE_WINDOW_MS) {
        const sec: number = (now - this.windowStart) / 1000;
        this.fps = Math.round(this.tickCount / sec);
        this.tickCount = 0;
        this.windowStart = now;
      }
    }, TICK_MS);
  }

  aboutToDisappear(): void {
    if (this.timerId >= 0) {
      clearInterval(this.timerId);
      this.timerId = -1;
    }
  }

  build() {
    if (this.overlayOn) {
      Column() {
        Text(`FPS≈${this.fps}  刷新率 ${this.refreshRate > 0 ? this.refreshRate : '?'}`)
          .fontSize(HMOS_FONT_CAPTION_M)
          // 调试浮层：任何主题下都固定深底白字，保证数据可读（token 由 SemanticColors 统一给出）。
          .fontColor(SemanticColors.perfOverlayFg())
        Text(`运行 ${this.elapsedSec}s`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(SemanticColors.perfOverlayFg())
      }
      .padding({ left: 8, right: 8, top: 4, bottom: 4 })
      // 同上：调试浮层固定半透明深底。
      .backgroundColor(SemanticColors.perfOverlayBg(ThemeTokens.current()))
      .borderRadius(HMOS_RADIUS_TAG)
      .hitTestBehavior(HitTestMode.Transparent)
      .margin({ top: 40, right: 8 })
    }
  }
}
