/**
 * Google Books 风格卷曲几何 —— 移植上游 legado
 *   core/transition/googlecurl/GoogleCurlGeometry.kt（MIT, karankalsi/PlayLikeCurl）
 *
 * 与现有 PageCurlGeometry（二次贝塞尔折线 + 整块镜像）的本质区别：
 *   · 整页按「波浪 + 透视」变形，不是一块平面折纸；
 *   · 逐列计算深度 z，列宽随透视非线性压缩（近处宽、卷起处窄）；
 *   · 逐列亮度随深度衰减，卷起的纸面自然变暗。
 *
 * 这正是真书翻页看到的「纸被卷成弧面、边缘透视收窄、明暗连续过渡」。
 * 纯数学、零 UI 依赖，可在 Node 侧单测。
 *
 * 当前只用于 PAGE_ANIM_IOS_CURL / PAGE_ANIM_GOOGLE_CURL 两档；
 * PAGE_ANIM_SIMULATION 保持原折页观感，避免破坏既有习惯。
 */

/** 一列的投影结果（坐标是归一化 0..1，交给渲染层乘页宽页高） */
export interface CurlColumnProjection {
  /** 列左边缘 x（归一化） */
  x: number;
  /** 列右边缘 x（归一化），可能比 x 小（透视翻转） */
  right: number;
  /** 列顶边 y（归一化） */
  top: number;
  /** 列底边 y（归一化） */
  bottom: number;
  /** 亮度 0..255 */
  brightness: number;
  /** 是否可见（z 越过视点或整列跑出屏幕时不可见） */
  visible: boolean;
}

/** 默认卷曲半径占页宽比例（上游 IosCurl/GoogleCurl 的常用值） */
export const GOOGLE_CURL_RADIUS_FRACTION: number = 0.08;

/** 逐列条带数：太少会看出折线，太多则每帧 drawImage 太多 */
export const GOOGLE_CURL_COLUMNS: number = 48;

export class GoogleCurlGeometry {
  /** 走到整页卷出屏幕所需的位移（0..1.05，构造时二分求得） */
  readonly exitTravel: number;

  private peakAmplitude: number;
  private travel: number = 0;
  private amplitude: number = 0;
  private movement: number = 0;

  constructor(radiusFraction: number = GOOGLE_CURL_RADIUS_FRACTION) {
    const r: number = Number.isFinite(radiusFraction)
      ? Math.min(Math.max(radiusFraction, 0.005), 0.3)
      : GOOGLE_CURL_RADIUS_FRACTION;
    this.peakAmplitude = r * 2.25;
    // 二分：找到「右边缘刚好退出屏幕」的 travel
    let low: number = 0;
    let high: number = 1.05;
    for (let i = 0; i < 48; i++) {
      const mid: number = (low + high) / 2;
      const a: number = this.peakAmplitude * Math.min(1, mid * 5);
      const m: number = Math.max(0, mid - 0.05);
      const z: number = this.depth(1, mid, a);
      const rightEdge: number = (0.5 - a - m) * 2 / (2 - z) + 0.5;
      if (rightEdge > 0) {
        low = mid;
      } else {
        high = mid;
      }
    }
    this.exitTravel = high;
  }

  /** 波浪深度：z = a · (sin(π/0.6 · (u − t)) + 1.1) */
  depth(u: number, t: number, a: number): number {
    return a * (Math.sin(Math.PI / 0.60 * (u - t)) + 1.1);
  }

  /** 设置进度 0..1（0 = 未翻，1 = 整页卷出） */
  update(progress: number): void {
    const p: number = Number.isFinite(progress) ? Math.min(Math.max(progress, 0), 1) : 0;
    this.travel = this.exitTravel * p;
    this.amplitude = this.peakAmplitude * Math.min(1, this.travel * 5);
    this.movement = Math.max(0, this.travel - 0.05);
  }

  /** 当前进度（单测/调试用） */
  currentTravel(): number {
    return this.travel;
  }

  /** 投影第 u 列（u ∈ [0,1]） */
  project(u: number): CurlColumnProjection {
    const z: number = this.depth(u, this.travel, this.amplitude);
    const perspective: number = 2 / (2 - z);
    const x: number = (u * (1 - this.amplitude) - this.movement - 0.5) * perspective + 0.5;
    const top: number = (0.5 - 0.5 * perspective);
    const bottom: number = (0.5 + 0.5 * perspective);
    const brightness: number = Math.round(Math.min(255, Math.max(0, 255 - z * 90)));
    return {
      x: x,
      right: x,
      top: top,
      bottom: bottom,
      brightness: brightness,
      visible: z < 1.9 && x > -1 && x < 2,
    };
  }
}
