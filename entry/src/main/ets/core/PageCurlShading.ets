/**
 * 仿真翻页的**着色模型** —— 纯数学、零 UI 依赖，可 Node 直测。
 *
 * 为什么单独拆出来：
 *   PageCurlGeometry 只回答「纸折到哪里」，而「看起来像不像纸」全在着色上。
 *   以前这些数字散在 PageCurlOverlay 的 Canvas 代码里手拍（4 档亮度、3px 硬描边），
 *   既不可断言，也没法对照别人调好的标定值。
 *
 * 参数来源：`Peyilo/PageCurl-Core`（MIT，legado 上游 app 实测在用的库）
 *   · MeshConstants.FADE_WEIGHTS = [0.5, 0.135, 0.0]   —— 半影 3 段不透明度
 *   · MeshConstants.FADE_STEPS   = [0.33, 0.66, 1.0]  —— 3 段相对扩散位置
 *   · PenumbraBuilder 的扩散半径 = R * (0.3R + 30) / (R + 50)
 *   · ShadowIntensityProfile.forTime：全程按进度 0.4 → 1.0 渐强
 *     （INNER 170 / OUTER 180，0..255 通道域）
 *
 * 那个库用**三角网格 + 逐顶点颜色**做软阴影和柱面光照；Canvas 2D 没有逐顶点着色，
 * 所以这里把它的标定值搬过来，用「多道递宽描边」逼近半影、用「多档渐变」逼近柱面。
 *
 * 几何前提（与 PageCurlGeometry 一致）：
 *   折线是 **corner ↔ touch 线段的垂直平分线**，
 *   折起的那一页（flap）在 corner 一侧，平铺部分在 touch 一侧。
 *   于是「任一点到折线的有符号距离」可以精确算出来 —— 这是软阴影和柱面光照的共同自变量。
 */

/** 半影 3 段的不透明度权重（来自 PageCurl-Core MeshConstants） */
export const CURL_FADE_WEIGHTS: number[] = [0.5, 0.135, 0.0];
/** 半影 3 段的相对扩散位置（同上） */
export const CURL_FADE_STEPS: number[] = [0.33, 0.66, 1.0];
/** 阴影强度下限系数（SAMPLE_LIMIT_RATIO） */
export const CURL_SHADOW_MIN_RATIO: number = 0.4;
/** 强度随进度的放大幅度（forTime 里的 *1.35） */
export const CURL_SHADOW_RAMP: number = 1.35;
/** 卷曲半径下限（vp）：太小会让扩散半径塌成 0，软阴影消失 */
export const CURL_MIN_ROLL_RADIUS: number = 8;
/** 收尾淡出所占的行程比例：折到最后这一段时整层淡出，避免「啪」地消失 */
export const CURL_EDGE_FADE_FRACTION: number = 0.12;

/** 折线基（垂直平分线的单位法向 + 线上一点） */
export class CurlFoldBasis {
  /** 单位法向：corner → touch */
  normalX: number = 0;
  normalY: number = 0;
  /** 折线上一点（corner 与 touch 的中点） */
  pivotX: number = 0;
  pivotY: number = 0;

  constructor(normalX: number, normalY: number, pivotX: number, pivotY: number) {
    this.normalX = normalX;
    this.normalY = normalY;
    this.pivotX = pivotX;
    this.pivotY = pivotY;
  }

  isFinite(): boolean {
    return Number.isFinite(this.normalX) && Number.isFinite(this.normalY)
      && Number.isFinite(this.pivotX) && Number.isFinite(this.pivotY);
  }
}

/** 一条半影带：铺多远 + 多不透明 */
export class CurlShadowBand {
  /** 相对扩散半径的位置（0..1） */
  offset: number = 0;
  /** 不透明度权重（0..1，已含强度与淡出修正） */
  alpha: number = 0;

  constructor(offset: number, alpha: number) {
    this.offset = offset;
    this.alpha = alpha;
  }
}

/** 柱面渐变的一档：位置 + 亮度（-1 全黑 .. +1 全白） */
export class CurlCylinderStop {
  offset: number = 0;
  luma: number = 0;

  constructor(offset: number, luma: number) {
    this.offset = offset;
    this.luma = luma;
  }
}

export class PageCurlShading {
  /**
   * 把值夹到 [lo, hi]。
   *
   * 三个退化输入要分开处理，不能一律落到 lo：
   *   · NaN      → lo（无法判断大小，取安全的低值）
   *   · +∞      → hi、−∞ → lo（这两种是「算出来无穷大」，方向是明确的）
   * 早期版本用 `!Number.isFinite(v)` 一律返回 lo，会把 +∞ 也能夹成下界 ——
   * 除法算出的无穷大会因此被当成「最小值」，是个真 bug。
   */
  static clamp(v: number, lo: number, hi: number): number {
    if (Number.isNaN(v)) {
      return lo;
    }
    if (v < lo) {
      return lo;
    }
    return v > hi ? hi : v;
  }

  /**
   * 卷曲半径估计。
   *
   * 折起那一页的宽度 = corner 到折线的距离 = |corner − touch| / 2
   * （折线是垂直平分线，这正是它到两端点的距离）。
   * 纸卷起来时这个宽度就是滚轴尺度，取它当半径。
   */
  static rollRadius(touchToCornerDistance: number, verticalFactor: number = 0.5): number {
    if (!Number.isFinite(touchToCornerDistance) || touchToCornerDistance <= 0) {
      return CURL_MIN_ROLL_RADIUS;
    }
    // 起手位置越高，卷轴越紧（半径小）；越靠底边越松（半径大）。
    // 默认 0.5 保持旧观感，老调用方传一个参数时结果不变。
    const v: number = PageCurlShading.clamp(
      Number.isFinite(verticalFactor) ? verticalFactor : 0.5, 0, 1);
    const gain: number = 0.85 + 0.30 * v;
    return Math.max(touchToCornerDistance * 0.5 * gain, CURL_MIN_ROLL_RADIUS);
  }

  /**
   * 软阴影扩散半径：R * (0.3R + 30) / (R + 50)（PageCurl-Core 原式）。
   * 半径小时扩散收缩得很快，半径大时趋近 0.3R —— 与真纸掀起的投影一致。
   */
  static spreadRadius(rollRadius: number): number {
    const r: number = Math.max(rollRadius, CURL_MIN_ROLL_RADIUS);
    return r * (r * 0.3 + 30) / (r + 50);
  }

  /**
   * 阴影强度（0.4 .. 1.0）：翻起初期纸还平、投影很淡；越翻越高越实。
   * 对应 PageCurl-Core 的 ShadowIntensityProfile.forTime。
   */
  static shadowIntensity(progress: number, verticalFactor: number = 0.5): number {
    const p: number = PageCurlShading.clamp(progress, 0, 1);
    const v: number = PageCurlShading.clamp(
      Number.isFinite(verticalFactor) ? verticalFactor : 0.5, 0, 1);
    const shade: number = p * CURL_SHADOW_RAMP * (0.9 + 0.2 * v);
    if (shade >= 1) {
      return 1;
    }
    if (shade <= CURL_SHADOW_MIN_RATIO) {
      return CURL_SHADOW_MIN_RATIO;
    }
    return shade;
  }

  /**
   * 三条半影带（只返回权重 > 0 的，即前两条；第三条权重 0 只是外边界）。
   *
   * @param touchToCornerDistance |corner − touch|
   * @param progress 翻页进度 0..1
   * @param edgeFade 收尾淡出系数 0..1（1 = 正常，0 = 完全淡出）
   */
  static shadowBands(touchToCornerDistance: number, progress: number,
    edgeFade: number = 1, verticalFactor: number = 0.5): CurlShadowBand[] {
    const radius: number = PageCurlShading.rollRadius(
      touchToCornerDistance, verticalFactor);
    const spread: number = PageCurlShading.spreadRadius(radius);
    const intensity: number = PageCurlShading.shadowIntensity(progress, verticalFactor);
    const fade: number = PageCurlShading.clamp(edgeFade, 0, 1);
    const out: CurlShadowBand[] = [];
    for (let i = 0; i < CURL_FADE_STEPS.length; i++) {
      const weight: number = CURL_FADE_WEIGHTS[i];
      if (weight <= 0) {
        continue;
      }
      out.push(new CurlShadowBand(
        CURL_FADE_STEPS[i] * spread,
        PageCurlShading.clamp(weight * intensity * fade, 0, 1)));
    }
    return out;
  }

  /**
   * 柱面亮度曲线：t = 0 在折线侧（折缝），t = 1 在页角侧。返回 -1..1（负=压暗，正=提亮）。
   *
   * 纸卷成圆柱时可见亮度随表面法向与视线的夹角变化。这里用 θ = t·π/2 当滚轴参数：
   *
   *     luma = 0.55·sin(2θ) − 0.30·cos(θ) − 0.10
   *
   * 三项各有物理含义，不是凑出来的：
   *   · −0.30·cos(θ)  折缝处 θ=0，表面与视线近乎平行（掠射）→ 最暗；
   *   · +0.55·sin(2θ) 滚轴顶点（θ=π/4，即 t≈0.5）正对视线 → 最亮；
   *   · −0.10         接近页角时纸已摊平、且是纸背背光 → 略微压暗回中性。
   *
   * 取值得：t=0 → −0.40（折缝最暗）、t=0.5 → +0.24（顶点最亮）、t=1 → −0.10（页角略暗）。
   * 之前这里是手拍 4 档（0.22 / 0.04 / −0.05 / −0.13），折缝侧只有 −0.05，
   * 折起区因此平得像色块 —— 那正是「不理想」的主要来源之一。
   */
  static cylinderLuma(t: number, tiltFactor: number = 0): number {
    const u: number = PageCurlShading.clamp(t, 0, 1);
    const theta: number = u * Math.PI / 2;
    const base: number = 0.55 * Math.sin(2 * theta) - 0.30 * Math.cos(theta) - 0.10;
    // 斜捏（折线与底边夹角大）时纸面受光更平，柱面明暗对比减弱。
    const tilt: number = PageCurlShading.clamp(
      Number.isFinite(tiltFactor) ? tiltFactor : 0, 0, 1);
    return base * (1 - 0.25 * tilt);
  }

  /** 柱面渐变的采样档（t 从 0 到 1，等距 count 档） */
  static cylinderStops(count: number = 6, tiltFactor: number = 0): CurlCylinderStop[] {
    const n: number = Math.max(Math.floor(count), 2);
    const out: CurlCylinderStop[] = [];
    for (let i = 0; i < n; i++) {
      const t: number = i / (n - 1);
      out.push(new CurlCylinderStop(t, PageCurlShading.cylinderLuma(t, tiltFactor)));
    }
    return out;
  }

  /**
   * 折线基：垂直平分线的单位法向 + 中点。
   * corner 与 touch 重合时返回 null（退化，调用方应跳过着色）。
   */
  static foldBasis(cornerX: number, cornerY: number, touchX: number,
    touchY: number): CurlFoldBasis | null {
    const dx: number = touchX - cornerX;
    const dy: number = touchY - cornerY;
    const len: number = Math.hypot(dx, dy);
    if (!Number.isFinite(len) || len < 0.001) {
      return null;
    }
    return new CurlFoldBasis(dx / len, dy / len,
      (cornerX + touchX) / 2, (cornerY + touchY) / 2);
  }

  /**
   * 某点到折线的有符号距离。
   * 正 = 在 touch 一侧（平铺部分），负 = 在 corner 一侧（折起部分）。
   */
  static foldSignedDistance(basis: CurlFoldBasis | null, px: number, py: number): number {
    if (basis === null) {
      return 0;
    }
    return (px - basis.pivotX) * basis.normalX + (py - basis.pivotY) * basis.normalY;
  }

  /**
   * 一边翻完的最大跨度 = 页面**对角线**长度。
   *
   * 归一化必须用对角线，不能用页宽：收尾终点是对角（触点从底角扫到对面顶角），
   * 那时跨度 = hypot(w,h) ≈ 1.25~2.24 倍页宽。用页宽归一会让进度虚高、
   * 淡出提前触发 —— 折页还没扫到一半就先淡没了（上一版的实际 bug）。
   */
  static maxSpan(pageWidth: number, pageHeight: number): number {
    const w: number = Number.isFinite(pageWidth) ? Math.max(pageWidth, 0) : 0;
    const h: number = Number.isFinite(pageHeight) ? Math.max(pageHeight, 0) : 0;
    return Math.hypot(w, h);
  }

  /**
   * 翻页进度 0..1：折起跨度占**对角线**的比例。
   * 触点刚离开页角时 ≈ 0，扫到对角完成时 = 1。
   */
  static turnProgress(touchX: number, touchY: number, cornerX: number, cornerY: number,
    maxSpan: number): number {
    if (!Number.isFinite(maxSpan) || maxSpan <= 0) {
      return 0;
    }
    const span: number = Math.hypot(touchX - cornerX, touchY - cornerY);
    return PageCurlShading.clamp(span / maxSpan, 0, 1);
  }

  /**
   * 收尾淡出系数：折页跨度接近**收尾目标跨度**时整层淡出，
   * 让收尾是「渐隐」而不是「啪地消失」。
   * 跨度 <= (1 - fraction) * maxSpan → 1（不淡出）；继续折 → 线性降到 0。
   *
   * @param maxSpan 收尾目标处的跨度 = |settledTouch − corner|。
   *
   * 三个基准都用错过的教训（按错误顺序）：
   *   ① 用**页宽**归一 —— 终点跨度可以超过页宽，折页在拖拽中途就被淡没；
   *   ② 用**对角线**归一 —— 400×800 时终点跨度是 715，对角线是 894，
   *      差 20%，折到终点时 fade 还停在 1，提交那一刻整层「啪」地消失；
   *   ③ 用**收尾目标跨度** —— 终点恰好 fade=0，与 commitTurn 无缝衔接。✓
   */
  static edgeFade(span: number, maxSpan: number): number {
    const max: number = Number.isFinite(maxSpan) ? maxSpan : 0;
    if (max <= 0) {
      return 0;
    }
    const fadeStart: number = max * (1 - CURL_EDGE_FADE_FRACTION);
    if (span <= fadeStart) {
      return 1;
    }
    const remain: number = max - span;
    if (remain <= 0) {
      return 0;
    }
    return PageCurlShading.clamp(remain / (max - fadeStart), 0, 1);
  }
}
