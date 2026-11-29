/**
 * 仿真翻页（卷曲）渲染层。
 *
 * 思路：
 *   · 下层「邻页」是**真实视图**（ReaderPage 已有 neighborLayer），这里不画；
 *   · 本层只画「当前页」：把 componentSnapshot 拿到的当前页快照按折页曲线切成两块 ——
 *       A 平铺部分：整页快照减去折起区域（用 destination-out 擦掉折起多边形）；
 *       B 折起的背面：把快照按镜像矩阵翻转，裁到折起多边形内，再压一层背面阴影。
 *   · 折起区域里没被 B 覆盖的部分是透明的 —— 露出下面的邻页，正是「翻过去看到下一页」。
 *   · 折缝两处阴影用线性渐变（角度取几何给出的 degrees）。
 *
 * 几何全部来自 core/PageCurlGeometry.ets（移植自参考项目 PageCurlGeometry.kt）。
 */
import { image } from '@kit.ImageKit';
import {
  CurlPoint, PageCurlFrame, PageCurlGeometry,
  CURL_BACK_SHADOW_ARGB, CURL_FRONT_SHADOW_ARGB
} from '../core/PageCurlGeometry';

/** 折起多边形的三条边共用的绘制函数 */
function tracePeeledPath(ctx: CanvasRenderingContext2D, f: PageCurlFrame, width: number,
  height: number): void {
  ctx.beginPath();
  ctx.moveTo(f.start1.x, f.start1.y);
  ctx.quadraticCurveTo(f.control1.x, f.control1.y, f.end1.x, f.end1.y);
  ctx.lineTo(f.touch.x, f.touch.y);
  ctx.lineTo(f.end2.x, f.end2.y);
  ctx.quadraticCurveTo(f.control2.x, f.control2.y, f.start2.x, f.start2.y);
  ctx.lineTo(f.corner.x, f.corner.y);
  ctx.closePath();
}

/** ARGB → rgba() 字符串 */
function rgbaOf(argb: number, alphaScale: number): string {
  const a: number = ((argb >>> 24) & 0xFF) / 255 * alphaScale;
  const r: number = (argb >>> 16) & 0xFF;
  const g: number = (argb >>> 8) & 0xFF;
  const b: number = argb & 0xFF;
  return `rgba(${r}, ${g}, ${b}, ${a.toFixed(3)})`;
}

@Component
export struct PageCurlOverlay {
  /**
   * 当前页快照；null = 还没抓到（此时整层不画，等于无效果）。
   *
   * 必须走 @StorageLink 而不是普通成员：普通成员只在组件初次创建时赋值，
   * 父组件的 @State 后来抓到了 PixelMap，这里读到的还是 null —— draw() 每帧
   * 都在开头 return，折页自然一次都画不出来。PixelMap 也不能用 @Prop（会深拷贝）。
   * 官方 PageFlip 示例同样用 @StorageLink('pagePixelMap') 传这个值。
   */
  @StorageLink('readerCurlSnapshot') snapshot: image.PixelMap | null = null;
  /** 快照版本号：变化时重绘 */
  @Prop @Watch('redraw') snapshotRev: number = 0;
  /** 触点（vp） */
  @Prop @Watch('redraw') touchX: number = 0;
  @Prop @Watch('redraw') touchY: number = 0;
  /** 锁定的页角 */
  @Prop @Watch('redraw') cornerX: number = 0;
  @Prop @Watch('redraw') cornerY: number = 0;
  /** 页面尺寸（vp） */
  @Prop pageWidth: number = 0;
  @Prop pageHeight: number = 0;
  /** 纸背底色（rgba 字符串）—— 调用方按当前主题传入，折页区才不会和正文两个色 */
  @Prop backPaperColor: string = 'rgba(250, 246, 238, 1)';
  /** 纸背边缘高光（rgba 字符串）—— 模拟纸张那一两像素的厚度 */
  @Prop edgeHighlightColor: string = 'rgba(255, 255, 255, 0.75)';
  /**
   * 是否激活（false = 整层清空）。
   * 必须挂 @Watch：置 false 时不重绘，画布会留着「折出屏幕外」那一帧 ——
   * 整页被压暗，翻完页屏幕就一直暗着（用户实测到的现象）。
   */
  @Prop @Watch('redraw') active: boolean = false;

  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private ready: boolean = false;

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
    // 诊断：确认 draw 是否被调用、贴图和触点是否就绪
    console.info('[CURL] draw active=' + this.active + ' snap=' + (this.snapshot !== null) +
      ' tx=' + Math.round(this.touchX) + ' cx=' + Math.round(this.cornerX) +
      ' w=' + Math.round(w) + ' rev=' + this.snapshotRev);
    if (!this.active || this.snapshot === null || w <= 0 || h <= 0) {
      return;
    }
    // 折起区已经盖满整页（触点到了对侧边缘）就停止绘制：
    // 这一帧画下去是「整页纸背 + 阴影」，看着就是一屏灰。
    // 直接留空让下层的真实邻页露出来 —— 官方 PageFlip 示例同样在绘制区域出窗口时停手。
    if (Math.abs(this.touchX - this.cornerX) >= w - 2) {
      console.info('[CURL] guarded: span=' + Math.round(Math.abs(this.touchX - this.cornerX)) + ' w=' + Math.round(w));
      return;
    }
    const frame: PageCurlFrame | null = PageCurlGeometry.calculate(
      w, h, this.touchX, this.touchY, new CurlPoint(this.cornerX, this.cornerY));
    if (frame === null) {
      return;
    }
    const pm: image.PixelMap = this.snapshot;

    // ── A：平铺部分 = 整页快照 − 折起多边形 ──
    ctx.save();
    ctx.drawImage(pm, 0, 0, w, h);
    ctx.globalCompositeOperation = 'destination-out';
    tracePeeledPath(ctx, frame, w, h);
    ctx.fillStyle = '#000000';
    ctx.fill();
    ctx.restore();

    // ── B：折起的背面 ──
    // 先铺纸张底色再叠镜像反字：只画镜像画布是透明的，反字会浮在邻页上，
    // 看着就是「一块半透明贴图」而不是一页纸。底色取正文背景提亮一档。
    ctx.save();
    tracePeeledPath(ctx, frame, w, h);
    ctx.clip();
    ctx.fillStyle = this.backPaperColor;
    ctx.fillRect(0, 0, w, h);
    ctx.transform(frame.mirror.scaleX, frame.mirror.skewX, frame.mirror.skewY,
      frame.mirror.scaleY, frame.mirror.translateX, frame.mirror.translateY);
    // 反字要看得清：太透明就成了纯色块，用户看到的是「一片灰」
    ctx.globalAlpha = 0.72;
    ctx.drawImage(pm, 0, 0, w, h);
    ctx.globalAlpha = 1;
    ctx.restore();

    // ── B 的背面阴影：从折缝往纸背渐暗（纸卷起来靠折缝那侧被压住，最暗） ──
    ctx.save();
    tracePeeledPath(ctx, frame, w, h);
    ctx.clip();
    const backGrad: CanvasGradient = ctx.createLinearGradient(
      frame.start1.x, frame.start1.y, frame.touch.x, frame.touch.y);
    backGrad.addColorStop(0, rgbaOf(CURL_BACK_SHADOW_ARGB, 0.9));
    backGrad.addColorStop(0.55, rgbaOf(CURL_BACK_SHADOW_ARGB, 0.32));
    backGrad.addColorStop(1, rgbaOf(CURL_BACK_SHADOW_ARGB, 0.05));
    ctx.fillStyle = backGrad;
    ctx.fillRect(0, 0, w, h);
    ctx.restore();

    // ── B 的卷曲明暗带：纸张卷起来是柱面，靠近折缝一侧迎光、靠近触点一侧背光 ──
    // 少了这一层，折起区就是一个平的色块（用户说的「全灰」）
    ctx.save();
    tracePeeledPath(ctx, frame, w, h);
    ctx.clip();
    const curlGrad: CanvasGradient = ctx.createLinearGradient(
      frame.start1.x, frame.start1.y, frame.touch.x, frame.touch.y);
    curlGrad.addColorStop(0, 'rgba(255, 255, 255, 0.22)');
    curlGrad.addColorStop(0.35, 'rgba(255, 255, 255, 0.04)');
    curlGrad.addColorStop(0.75, 'rgba(0, 0, 0, 0.05)');
    curlGrad.addColorStop(1, 'rgba(0, 0, 0, 0.13)');
    ctx.fillStyle = curlGrad;
    ctx.fillRect(0, 0, w, h);
    ctx.restore();

    // ── B 的边缘高光：纸张厚度只有一两像素，加一道亮边才不像抠图 ──
    ctx.save();
    ctx.beginPath();
    ctx.moveTo(frame.start1.x, frame.start1.y);
    ctx.quadraticCurveTo(frame.control1.x, frame.control1.y, frame.end1.x, frame.end1.y);
    ctx.lineTo(frame.touch.x, frame.touch.y);
    ctx.lineTo(frame.end2.x, frame.end2.y);
    ctx.quadraticCurveTo(frame.control2.x, frame.control2.y, frame.start2.x, frame.start2.y);
    ctx.strokeStyle = this.edgeHighlightColor;
    ctx.lineWidth = 1.5;
    ctx.stroke();
    ctx.restore();

    // ── 折缝前侧阴影：平铺部分贴着折线的一窄条 ──
    ctx.save();
    ctx.beginPath();
    ctx.moveTo(frame.start1.x, frame.start1.y);
    ctx.quadraticCurveTo(frame.control1.x, frame.control1.y, frame.end1.x, frame.end1.y);
    ctx.lineTo(frame.touch.x, frame.touch.y);
    ctx.lineTo(frame.end2.x, frame.end2.y);
    ctx.quadraticCurveTo(frame.control2.x, frame.control2.y, frame.start2.x, frame.start2.y);
    ctx.strokeStyle = rgbaOf(CURL_FRONT_SHADOW_ARGB, 1);
    ctx.lineWidth = 3;
    ctx.stroke();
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
