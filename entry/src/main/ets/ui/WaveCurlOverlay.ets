/**
 * Google/iOS 风格卷曲渲染层 —— 逐列波浪 + 透视 + 明暗。
 *
 * 和 PageCurlOverlay（二次贝塞尔折线 + 整块镜像）的区别：
 *   · 整页按列投影，列宽随深度非线性压缩，卷起处自然收窄；
 *   · 每列按 z 衰减亮度，形成连续的纸面明暗；
 *   · 未覆盖区域透明，直接露出下层邻页（真书翻页看到下一页）。
 *
 * 数学在 core/GoogleCurlGeometry.ets（纯函数、已单测），这里只做 Canvas 绘制。
 * 只用于 PAGE_ANIM_IOS_CURL / PAGE_ANIM_GOOGLE_CURL 两档。
 */

import { image } from '@kit.ImageKit';
import {
  GoogleCurlGeometry, CurlColumnProjection, GOOGLE_CURL_COLUMNS
} from '../core/GoogleCurlGeometry';

@Component
export struct WaveCurlOverlay {
  /** 当前页快照（走 @StorageLink，同 PageCurlOverlay 的原因） */
  @StorageLink('readerCurlSnapshot') snapshot: image.PixelMap | null = null;
  @Prop @Watch('redraw') snapshotRev: number = 0;
  /** 翻页进度 0..1（由 ReaderPage 从触点位移算出） */
  @Prop @Watch('redraw') progress: number = 0;
  /** 是否激活 */
  @Prop @Watch('redraw') active: boolean = false;
  @Prop pageWidth: number = 0;
  @Prop pageHeight: number = 0;
  /** false = 回翻，整层水平镜像 */
  @Prop forward: boolean = true;

  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private ready: boolean = false;
  private geo: GoogleCurlGeometry = new GoogleCurlGeometry(0.08);

  private redraw(): void {
    if (this.ready) {
      this.draw();
    }
  }

  private draw(): void {
    const w: number = this.pageWidth;
    const h: number = this.pageHeight;
    const ctx: CanvasRenderingContext2D = this.ctx;
    try {
      ctx.clearRect(0, 0, w, h);
    } catch (e) {
      return;
    }
    if (!this.active || this.snapshot === null || w <= 0 || h <= 0
      || this.progress <= 0.002) {
      return;
    }

    const pm: image.PixelMap = this.snapshot;
    // 源尺寸是像素，目标尺寸是 vp；两者比例一致，逐列按比例截取即可
    let srcW: number = w;
    let srcH: number = h;
    try {
      const info: image.ImageInfo = pm.getImageInfoSync();
      srcW = info.size.width > 0 ? info.size.width : w;
      srcH = info.size.height > 0 ? info.size.height : h;
    } catch (e) {
      // 拿不到就按 vp 比例截，drawImage 自己会缩放
    }

    ctx.save();
    if (!this.forward) {
      // 回翻：整层水平镜像，模型本身仍按「从右往左卷」算
      ctx.translate(w, 0);
      ctx.scale(-1, 1);
    }

    this.geo.update(this.progress);
    const cols: number = GOOGLE_CURL_COLUMNS;
    let prev: CurlColumnProjection = this.geo.project(0);
    for (let i = 1; i <= cols; i++) {
      const cur: CurlColumnProjection = this.geo.project(i / cols);
      // 透视把列压到宽度为 0 或翻转时，这一段已经卷到背面，跳过
      if (prev.visible && cur.x > prev.x + 0.00001) {
        const dx: number = prev.x * w;
        const dw: number = (cur.x - prev.x) * w;
        const dy: number = prev.top * h;
        const dh: number = (prev.bottom - prev.top) * h;
        ctx.drawImage(pm,
          ((i - 1) / cols) * srcW, 0, srcW / cols, srcH,
          dx, dy, dw, dh);
        // 逐列明暗：深度越大越暗，卷起处形成连续阴影而不是一条硬线
        const luma: number = Math.min(prev.brightness, cur.brightness);
        const dark: number = (255 - luma) / 255;
        if (dark > 0.01) {
          ctx.fillStyle = `rgba(0, 0, 0, ${(dark * 0.62).toFixed(3)})`;
          ctx.fillRect(dx, dy, dw, dh);
        }
      }
      prev = cur;
    }
    ctx.restore();
  }

  build() {
    Canvas(this.ctx)
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.None)
      .onReady(() => {
        this.ready = true;
        this.draw();
      })
  }
}
