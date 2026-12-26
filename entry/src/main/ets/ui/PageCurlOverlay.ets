/**
 * 仿真翻页（卷曲）渲染层。
 *
 * 思路：
 *   · 下层「邻页」是**真实视图**（ReaderPage 已有 neighborLayer），这里不画；
 *   · 本层只画「当前页」：把 componentSnapshot 拿到的当前页快照按折页曲线切成两块 ——
 *       A 平铺部分：整页快照减去折起区域（用 destination-out 擦掉折起多边形）；
 *       B 折起的背面：把快照按镜像矩阵翻转，裁到折起多边形内，再压一层背面阴影。
 *   · 折起区域里没被 B 覆盖的部分是透明的 —— 露出下面的邻页，正是「翻过去看到下一页」。
 *
 * 着色全部来自 core/PageCurlShading.ets（标定值取自 Peyilo/PageCurl-Core）：
 *   · 折缝阴影不再是 3px 硬线，而是 3 段**半影带**（权重 0.5 / 0.135，位置 0.33 / 0.66），
 *     扩散半径按 R(0.3R+30)/(R+50)，强度按翻页进度 0.4→1.0 渐强；
 *   · 折起区的明暗不再是手拍 4 档，而是 cos 柱面光照采样（折缝暗 → 滚轴顶点亮 → 页角回中间）；
 *   · 渐变的两个端点取「折线与 corner 的连线」—— 因为 corner 关于折线的镜像点正好是 touch，
 *     这条线就是纸卷展开的参数轴，比原来随便取 start1→touch 更符合几何。
 *   · 收尾阶段整层按 edgeFade 淡出，避免折到边缘时「啪」地整层消失。
 *
 * 几何来自 core/PageCurlGeometry.ets（移植自参考项目 PageCurlGeometry.kt）。
 */
import { image } from '@kit.ImageKit';
import {
  CurlPoint, PageCurlFrame, PageCurlGeometry,
  CURL_BACK_SHADOW_ARGB, CURL_FRONT_SHADOW_ARGB
} from '../core/PageCurlGeometry';
import {
  CurlCylinderStop, CurlShadowBand, PageCurlShading
} from '../core/PageCurlShading';
import { SemanticColors } from '../theme/SemanticColors';
import { ThemeTokens } from '../theme/ThemeTokens';

/** 折起多边形：三条边（两条二次贝塞尔 + 一条直线到触点） */
function tracePeeledPath(ctx: CanvasRenderingContext2D, f: PageCurlFrame): void {
  ctx.beginPath();
  ctx.moveTo(f.start1.x, f.start1.y);
  ctx.quadraticCurveTo(f.control1.x, f.control1.y, f.end1.x, f.end1.y);
  ctx.lineTo(f.touch.x, f.touch.y);
  ctx.lineTo(f.end2.x, f.end2.y);
  ctx.quadraticCurveTo(f.control2.x, f.control2.y, f.start2.x, f.start2.y);
  ctx.lineTo(f.corner.x, f.corner.y);
  ctx.closePath();
}

/** 只描折线本体（不含到 corner 的那条直边）—— 阴影和边缘高光只该贴着折线 */
function traceFoldCurve(ctx: CanvasRenderingContext2D, f: PageCurlFrame): void {
  ctx.beginPath();
  ctx.moveTo(f.start1.x, f.start1.y);
  ctx.quadraticCurveTo(f.control1.x, f.control1.y, f.end1.x, f.end1.y);
  ctx.lineTo(f.touch.x, f.touch.y);
  ctx.lineTo(f.end2.x, f.end2.y);
  ctx.quadraticCurveTo(f.control2.x, f.control2.y, f.start2.x, f.start2.y);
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
  /** 起手 y（vp）；-1 表示未提供，退化为中性 0.5。位置感应只对起手位置敏感 */
  @Prop capturedY: number = -1;
  /** 锁定的页角 */
  @Prop @Watch('redraw') cornerX: number = 0;
  @Prop @Watch('redraw') cornerY: number = 0;
  /** 页面尺寸（vp） */
  @Prop pageWidth: number = 0;
  @Prop pageHeight: number = 0;
  /**
   * 收尾目标跨度 = |settledTouch − corner|，由 ReaderPage 在起手时算好传入。
   * 进度与淡出都以它为基准：终点时 span 正好等于 maxSpan，fade 恰好归零，
   * 与 commitTurn 无缝衔接。传 0 时回退到对角线长度（退化保护）。
   */
  @Prop maxSpan: number = 0;
  /** 纸背底色（rgba 字符串）—— 调用方按当前主题传入，折页区才不会和正文两个色 */
  @Prop backPaperColor: string = SemanticColors.backPaperRgba(ThemeTokens.forDark(false).background);
  /** 纸背边缘高光（rgba 字符串）—— 模拟纸张那一两像素的厚度 */
  @Prop edgeHighlightColor: string = SemanticColors.edgeHighlightRgba(false);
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

  private tiltFactor(f: PageCurlFrame): number {
    const angle: number = Math.abs(f.degrees);
    return Math.min(Math.max(angle / 90, 0), 1);
  }

  /** 柱面光照：从折线侧（t=0）到页角侧（t=1）铺多档 cos 亮度 */
  private paintCylinder(ctx: CanvasRenderingContext2D, f: PageCurlFrame,
    w: number, h: number, fade: number, tilt: number): void {
    // corner 关于折线的镜像点正是 touch，所以「折线中点 → corner」就是纸卷展开的参数轴
    const fromX: number = (f.corner.x + f.touch.x) / 2;
    const fromY: number = (f.corner.y + f.touch.y) / 2;
    const toX: number = f.corner.x;
    const toY: number = f.corner.y;
    if (Math.hypot(toX - fromX, toY - fromY) < 0.5) {
      return;
    }
    const grad: CanvasGradient = ctx.createLinearGradient(fromX, fromY, toX, toY);
    const stops: CurlCylinderStop[] = PageCurlShading.cylinderStops(6, tilt);
    for (let i = 0; i < stops.length; i++) {
      const luma: number = stops[i].luma * fade;
      const alpha: number = Math.min(Math.abs(luma), 1);
      // 正亮度用白色提亮，负亮度用黑色压暗；颜色本身保持中性的 0x11 灰
      const color: string = luma >= 0
        ? `rgba(255, 255, 255, ${alpha.toFixed(3)})`
        : `rgba(0, 0, 0, ${alpha.toFixed(3)})`;
      grad.addColorStop(stops[i].offset, color);
    }
    ctx.fillStyle = grad;
    ctx.fillRect(0, 0, w, h);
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
    if (!this.active || this.snapshot === null || w <= 0 || h <= 0) {
      return;
    }

    const span: number = Math.hypot(this.touchX - this.cornerX, this.touchY - this.cornerY);
    // 归一化基准 = 收尾目标跨度（由 ReaderPage 起手时算好传入）；
    // 没传就退回对角线长度。用页宽/对角线归一都会让折页在中途被淡没。
    const maxSpan: number = this.maxSpan > 0 ? this.maxSpan : PageCurlShading.maxSpan(w, h);
    // 收尾淡出：折到接近终点时整层渐隐，取代原来「跨度够了就 return」的硬切
    const fade: number = PageCurlShading.edgeFade(span, maxSpan);
    if (fade <= 0.002) {
      return;
    }
    // 起手位置（上/下半屏）只改参数，不改折线拓扑：避免此前的自交/撕裂回归。
    const verticalFactor: number = this.capturedY >= 0 && h > 0
      ? Math.min(Math.max(this.capturedY / h, 0), 1) : 0.5;
    const backGain: number = 0.85 + 0.30 * verticalFactor;

    const frame: PageCurlFrame | null = PageCurlGeometry.calculate(
      w, h, this.touchX, this.touchY, new CurlPoint(this.cornerX, this.cornerY));
    if (frame === null) {
      return;
    }
    const pm: image.PixelMap = this.snapshot;
    const progress: number = PageCurlShading.turnProgress(
      this.touchX, this.touchY, this.cornerX, this.cornerY, maxSpan);

    // ── A：平铺部分 = 整页快照 − 折起多边形 ──
    ctx.save();
    ctx.drawImage(pm, 0, 0, w, h);
    ctx.globalCompositeOperation = 'destination-out';
    tracePeeledPath(ctx, frame);
    // destination-out 合成只取 alpha，颜色值本身无关；固定黑避免误认为主题色硬编码。
    ctx.fillStyle = SemanticColors.canvasClearHex();
    ctx.fill();
    ctx.restore();

    // ── B：折起的背面 ──
    // 先铺纸张底色再叠镜像反字：只画镜像画布是透明的，反字会浮在邻页上，
    // 看着就是「一块半透明贴图」而不是一页纸。底色取正文背景提亮一档。
    ctx.save();
    tracePeeledPath(ctx, frame);
    ctx.clip();
    ctx.fillStyle = this.backPaperColor;
    ctx.fillRect(0, 0, w, h);
    ctx.transform(frame.mirror.scaleX, frame.mirror.skewX, frame.mirror.skewY,
      frame.mirror.scaleY, frame.mirror.translateX, frame.mirror.translateY);
    // 反字要看得清：太透明就成了纯色块，用户看到的是「一片灰」
    ctx.globalAlpha = 0.72 * fade;
    ctx.drawImage(pm, 0, 0, w, h);
    ctx.globalAlpha = 1;
    ctx.restore();

    // ── B 的柱面光照：折缝侧暗 → 滚轴顶点亮 → 页角侧回到中间 ──
    ctx.save();
    tracePeeledPath(ctx, frame);
    ctx.clip();
    this.paintCylinder(ctx, frame, w, h, fade, this.tiltFactor(frame));
    ctx.restore();

    // ── B 的背面阴影：叠加一点整体压暗（折缝侧最重） ──
    // 弧度明暗现在主要由柱面光照负责，这里只留很轻的一层，避免折缝处叠成死黑。
    ctx.save();
    tracePeeledPath(ctx, frame);
    ctx.clip();
    const backGrad: CanvasGradient = ctx.createLinearGradient(
      frame.start1.x, frame.start1.y, frame.touch.x, frame.touch.y);
    backGrad.addColorStop(0, rgbaOf(CURL_BACK_SHADOW_ARGB, 0.5 * fade * backGain));
    backGrad.addColorStop(0.55, rgbaOf(CURL_BACK_SHADOW_ARGB, 0.18 * fade * backGain));
    backGrad.addColorStop(1, rgbaOf(CURL_BACK_SHADOW_ARGB, 0.03 * fade * backGain));
    ctx.fillStyle = backGrad;
    ctx.fillRect(0, 0, w, h);
    ctx.restore();

    // ── B 的边缘高光：纸张厚度只有一两像素，加一道亮边才不像抠图 ──
    ctx.save();
    traceFoldCurve(ctx, frame);
    ctx.strokeStyle = this.edgeHighlightColor;
    ctx.globalAlpha = 0.75 * fade;
    ctx.lineWidth = 1.2;
    ctx.stroke();
    ctx.globalAlpha = 1;
    ctx.restore();

    // ── 折缝投到下方的影子：3 段半影带（由宽到窄叠），取代原来的单根 3px 硬线 ──
    const bands: CurlShadowBand[] = PageCurlShading.shadowBands(
      span, progress, fade, verticalFactor);
    for (let i = 0; i < bands.length; i++) {
      const band: CurlShadowBand = bands[i];
      if (band.offset < 0.5 || band.alpha <= 0.001) {
        continue;
      }
      ctx.save();
      traceFoldCurve(ctx, frame);
      ctx.strokeStyle = rgbaOf(CURL_FRONT_SHADOW_ARGB, band.alpha);
      // 描边以折线为中心，两侧各铺 offset，正好覆盖一条「从折线向外扩散」的带
      ctx.lineWidth = band.offset * 2;
      ctx.lineJoin = 'round';
      ctx.stroke();
      ctx.restore();
    }

    // ── 折线核心一条窄暗线：纸被折出折痕，最贴近折线处最深 ──
    ctx.save();
    traceFoldCurve(ctx, frame);
    ctx.strokeStyle = rgbaOf(CURL_FRONT_SHADOW_ARGB, 0.55 * fade);
    ctx.lineWidth = 1.6;
    ctx.lineJoin = 'round';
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
