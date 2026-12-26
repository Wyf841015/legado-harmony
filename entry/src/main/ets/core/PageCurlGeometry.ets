/**
 * 仿真翻页（卷曲）几何 —— 逐行移植参考项目
 *   feature/reader/core/transition/PageCurlGeometry.kt（243 行）
 *
 * 移植口径：
 *   · 「页角 + 触点 + 两条二次贝塞尔」构成折页曲线，端点用直线求交（cross）收口；
 *   · 折页背面用 3x3 镜像矩阵（scaleX/skewX/skewY/scaleY + 平移）表达，Canvas 侧
 *     `ctx.transform` 直接用这 6 个数；
 *   · 阴影三档颜色沿用 ReaderCurlVisualPolicy（0x99111111 / 0x4D111111 / 0x73333333；
 *     参考项目已按「约六成」调轻，直接用它的值，不再自己拍脑袋）；
 *   · 收尾时长 settleDurationMillis 按剩余距离折算，下限是基准的 25%。
 *
 * 本文件**纯数学、零 UI 依赖**（仅从 theme/SemanticColors 取纯函数阴影色），
 * 可在 Node 侧单测（不引 Canvas / ArkUI）。
 */

import { SemanticColors } from '../theme/SemanticColors';

/** 折页点 */
export class CurlPoint {
  x: number = 0;
  y: number = 0;

  constructor(x: number, y: number) {
    this.x = x;
    this.y = y;
  }

  isFinite(): boolean {
    return Number.isFinite(this.x) && Number.isFinite(this.y);
  }
}

/** 折页背面的镜像变换（Canvas ctx.transform 的 6 个参数） */
export class CurlMirror {
  scaleX: number = 1;
  skewX: number = 0;
  skewY: number = 0;
  scaleY: number = 1;
  translateX: number = 0;
  translateY: number = 0;

  constructor(scaleX: number, skewX: number, skewY: number, scaleY: number,
    translateX: number, translateY: number) {
    this.scaleX = scaleX;
    this.skewX = skewX;
    this.skewY = skewY;
    this.scaleY = scaleY;
    this.translateX = translateX;
    this.translateY = translateY;
  }
}

/** 一帧折页几何（对应 Kotlin PageCurlFrame） */
export class PageCurlFrame {
  touch: CurlPoint = new CurlPoint(0, 0);
  corner: CurlPoint = new CurlPoint(0, 0);
  control1: CurlPoint = new CurlPoint(0, 0);
  control2: CurlPoint = new CurlPoint(0, 0);
  start1: CurlPoint = new CurlPoint(0, 0);
  start2: CurlPoint = new CurlPoint(0, 0);
  end1: CurlPoint = new CurlPoint(0, 0);
  end2: CurlPoint = new CurlPoint(0, 0);
  vertex1: CurlPoint = new CurlPoint(0, 0);
  vertex2: CurlPoint = new CurlPoint(0, 0);
  /** 折线角度（度），阴影渐变方向用 */
  degrees: number = 0;
  /** 触点到页角距离 */
  touchToCornerDistance: number = 0;
  mirror: CurlMirror = new CurlMirror(1, 0, 0, 1, 0, 0);

  isValid(): boolean {
    return this.touch.isFinite() && this.corner.isFinite() && this.control1.isFinite()
      && this.control2.isFinite() && this.start1.isFinite() && this.start2.isFinite()
      && this.end1.isFinite() && this.end2.isFinite() && this.vertex1.isFinite()
      && this.vertex2.isFinite();
  }
}

/** 折页三档阴影（颜色统一从 SemanticColors 取，此处仅导出兼容别名） */
export const CURL_BACK_SHADOW_ARGB: number = SemanticColors.curlShadowBack();
export const CURL_FRONT_SHADOW_ARGB: number = SemanticColors.curlShadowFront();
export const CURL_FOLDER_SHADOW_ARGB: number = SemanticColors.curlShadowFolder();

/** 收尾时长下限占基准的比例 */
const MIN_SETTLE_FRACTION: number = 0.25;

/** 默认收尾基准时长（参考项目 ReaderPageTurnSpeed.BASE_DURATION_MILLIS） */
export const CURL_BASE_DURATION_MILLIS: number = 360;

/**
 * 收尾时折线**上端**从右上角再向左收进的比例（相对页宽）。
 *
 * 用户要求「翻到最后的时候，顶部再向左一点」：折线上端停在右上角时顶部刚好
 * 贴边、卷得不够；往左收进一点后顶部整块都被带起来，折起面积也从 50% 涨到
 * (1 + ratio) / 2 —— 0.15 对应 57.5%。
 *
 * 这个值只影响**收尾终点**，拖拽过程中折线仍然跟手指走。
 */
export const CURL_SETTLE_TOP_INSET_RATIO: number = 0.15;

/** 数值替换：Kotlin 的 takeUnless{abs(it) < eps} ?: fallback */
function avoidZero(v: number, eps: number, fallback: number): number {
  return Math.abs(v) < eps ? fallback : v;
}

/** 两直线交点；平行返回 null */
function cross(p1: CurlPoint, p2: CurlPoint, p3: CurlPoint, p4: CurlPoint): CurlPoint | null {
  const dx1: number = p2.x - p1.x;
  const dx2: number = p4.x - p3.x;
  if (Math.abs(dx1) < 0.0001 || Math.abs(dx2) < 0.0001) {
    return null;
  }
  const a1: number = (p2.y - p1.y) / dx1;
  const b1: number = p1.y - a1 * p1.x;
  const a2: number = (p4.y - p3.y) / dx2;
  const b2: number = p3.y - a2 * p3.x;
  if (Math.abs(a1 - a2) < 0.0001) {
    return null;
  }
  const x: number = (b2 - b1) / (a1 - a2);
  return new CurlPoint(x, a1 * x + b1);
}

/** 折页背面镜像矩阵 */
function mirrorOf(corner: CurlPoint, c1: CurlPoint, c2: CurlPoint): CurlMirror {
  const dx: number = corner.x - c1.x;
  const dy: number = c2.y - corner.y;
  const distance: number = Math.max(Math.hypot(dx, dy), 0.0001);
  const f8: number = dx / distance;
  const f9: number = dy / distance;
  const sx: number = 1 - 2 * f9 * f9;
  const skew: number = 2 * f8 * f9;
  const sy: number = 1 - 2 * f8 * f8;
  return new CurlMirror(sx, skew, skew, sy,
    c1.x - (sx * c1.x + skew * c1.y), c1.y - (skew * c1.x + sy * c1.y));
}

/** 折页控制点对 */
class ControlPair {
  c1: CurlPoint;
  c2: CurlPoint;

  constructor(c1: CurlPoint, c2: CurlPoint) {
    this.c1 = c1;
    this.c2 = c2;
  }
}

function controlsOf(point: CurlPoint, corner: CurlPoint): ControlPair {
  const middleX: number = (point.x + corner.x) / 2;
  const middleY: number = (point.y + corner.y) / 2;
  const dx: number = avoidZero(corner.x - middleX, 0.0001, 0.0001);
  const dy: number = avoidZero(corner.y - middleY, 0.0001, 0.1);
  const c1: CurlPoint = new CurlPoint(
    middleX - (corner.y - middleY) * (corner.y - middleY) / dx, corner.y);
  const c2: CurlPoint = new CurlPoint(
    corner.x, middleY - (corner.x - middleX) * (corner.x - middleX) / dy);
  return new ControlPair(c1, c2);
}

export class PageCurlGeometry {
  /**
   * 计算一帧折页。
   * @param width 页宽
   * @param height 页高
   * @param inputX 触点 x（允许页外，收尾时会把触点送出屏幕）
   * @param inputY 触点 y
   * @param lockedCorner 锁定的页角；null = 按触点所在象限自动选
   */
  static calculate(width: number, height: number, inputX: number, inputY: number,
    lockedCorner: CurlPoint | null = null): PageCurlFrame | null {
    const first: PageCurlFrame | null = PageCurlGeometry.compute(width, height, inputX, inputY, lockedCorner);
    if (first !== null) {
      return first;
    }
    // 退化帧（触点在页边缘 / 两线近平行）→ 微扰 0.5vp 重算一次。
    // 上游这里直接返回 null（调用方沿用上一帧），鸿蒙侧若不重算就会出现「折页卡住不动」，
    // 所以这里补一次重试；仍失败才返回 null。
    // 四个方向 × 三档距离全试一遍（最多 12 次纯算术，代价可忽略）
    const offsets: number[] = [0.5, 1.5, 3];
    for (let i = 0; i < offsets.length; i++) {
      const d: number = offsets[i];
      const signs: number[] = [1, -1];
      for (let sx = 0; sx < signs.length; sx++) {
        for (let sy = 0; sy < signs.length; sy++) {
          const retry: PageCurlFrame | null = PageCurlGeometry.compute(
            width, height, inputX + signs[sx] * d, inputY + signs[sy] * d, lockedCorner);
          if (retry !== null) {
            return retry;
          }
        }
      }
    }
    return null;
  }

  /** 原始几何计算（不做重试） */
  private static compute(width: number, height: number, inputX: number, inputY: number,
    lockedCorner: CurlPoint | null): PageCurlFrame | null {
    if (width <= 0 || height <= 0) {
      return null;
    }
    const corner: CurlPoint = lockedCorner !== null ? lockedCorner
      : new CurlPoint(inputX <= width / 2 ? 0 : width, inputY <= height / 2 ? 0 : height);
    // 触点在页内时收敛到 .1 边界避免退化；页外保持原值（收尾要让折页滑出屏幕）
    const touchX: number = (inputX < 0 || inputX > width) ? inputX
      : Math.min(Math.max(inputX, 0.1), width - 0.1);
    const touchY: number = Math.min(Math.max(inputY, 0.1), height - 0.1);
    let touch: CurlPoint = new CurlPoint(touchX, touchY);

    let pair: ControlPair = controlsOf(touch, corner);
    let control1: CurlPoint = pair.c1;
    let control2: CurlPoint = pair.c2;
    let start1: CurlPoint = new CurlPoint(control1.x - (corner.x - control1.x) / 2, corner.y);

    // start1 越界时反解触点，让折页起点回到页内（上游同一套修正）
    if (touch.x > 0 && touch.x < width && (start1.x < 0 || start1.x > width)) {
      if (start1.x < 0) {
        start1 = new CurlPoint(width - start1.x, start1.y);
      }
      const f1: number = Math.max(Math.abs(corner.x - touch.x), 0.1);
      const f2: number = width * f1 / start1.x;
      const adjustedX: number = Math.abs(corner.x - f2);
      const f3: number = Math.abs(corner.x - adjustedX) * Math.abs(corner.y - touch.y) / f1;
      touch = new CurlPoint(adjustedX, Math.abs(corner.y - f3));
      pair = controlsOf(touch, corner);
      control1 = pair.c1;
      control2 = pair.c2;
      start1 = new CurlPoint(control1.x - (corner.x - control1.x) / 2, corner.y);
    }

    const start2: CurlPoint = new CurlPoint(corner.x, control2.y - (corner.y - control2.y) / 2);
    const end1: CurlPoint | null = cross(touch, control1, start1, start2);
    if (end1 === null) {
      return null;
    }
    const end2: CurlPoint | null = cross(touch, control2, start1, start2);
    if (end2 === null) {
      return null;
    }
    const vertex1: CurlPoint = new CurlPoint(
      (start1.x + 2 * control1.x + end1.x) / 4, (2 * control1.y + start1.y + end1.y) / 4);
    const vertex2: CurlPoint = new CurlPoint(
      (start2.x + 2 * control2.x + end2.x) / 4, (2 * control2.y + start2.y + end2.y) / 4);
    const distance: number = Math.hypot(touch.x - corner.x, touch.y - corner.y);
    const degrees: number = Math.atan2(control1.x - corner.x, control2.y - corner.y) * 180 / Math.PI;

    const frame: PageCurlFrame = new PageCurlFrame();
    frame.touch = touch;
    frame.corner = corner;
    frame.control1 = control1;
    frame.control2 = control2;
    frame.start1 = start1;
    frame.start2 = start2;
    frame.end1 = end1;
    frame.end2 = end2;
    frame.vertex1 = vertex1;
    frame.vertex2 = vertex2;
    frame.degrees = degrees;
    frame.touchToCornerDistance = distance;
    frame.mirror = mirrorOf(corner, control1, control2);
    return frame.isValid() ? frame : null;
  }

  /** 收尾时长：按剩余折页距离折算，下限为基准的 25% */
  static settleDurationMillis(currentX: number, targetX: number, pageWidth: number,
    baseDurationMillis: number = CURL_BASE_DURATION_MILLIS): number {
    if (pageWidth <= 0 || baseDurationMillis <= 0) {
      return 0;
    }
    const distance: number = Math.abs(targetX - currentX);
    if (distance < 0.01) {
      return 0;
    }
    const minDuration: number = Math.max(Math.floor(baseDurationMillis * MIN_SETTLE_FRACTION), 1);
    return Math.max(Math.floor(baseDurationMillis * distance / pageWidth), minDuration);
  }

  /**
   * 收尾时长：按**二维位移**占对角线的比例折算，下限为基准的 25%。
   *
   * 为什么不用 settleDurationMillis(currentX, targetX, pageWidth)：
   *   收尾终点现在是对角（触点从底角扫到对面顶角），y 要跨过一整屏高。
   *   只按 x 距离算会严重低估 —— 位移 200vp 却要同时走 800vp 的高，
   *   折算出来 180ms，动画会「一帧扫完」，看不到折线转成对角的过程。
   */
  static settleDurationForTravel(travel: number, maxSpan: number,
    baseDurationMillis: number = CURL_BASE_DURATION_MILLIS): number {
    if (!Number.isFinite(travel) || !Number.isFinite(maxSpan) || maxSpan <= 0
      || baseDurationMillis <= 0 || travel < 0.01) {
      return 0;
    }
    const minDuration: number = Math.max(Math.floor(baseDurationMillis * MIN_SETTLE_FRACTION), 1);
    return Math.max(Math.floor(baseDurationMillis * travel / maxSpan), minDuration);
  }

  /**
   * 拖拽时把触点夹在页内（离锁定角留 inset），避免贝塞尔控制点塌陷。
   * @param forward true = 向后翻（从右向左掏），页角在右下
   */
  static dragX(forward: boolean, rawX: number, pageWidth: number, snapFraction: number = 0.04): number {
    if (pageWidth <= 0) {
      return rawX;
    }
    const inset: number = Math.max(pageWidth * snapFraction, 1);
    if (forward) {
      return Math.min(Math.max(rawX, 0), pageWidth - inset);
    }
    return Math.min(Math.max(rawX, inset), pageWidth);
  }

  /**
   * 收尾终点 x：提交则折到对侧边缘，取消则回原位。
   *
   * 这里**不能**返回 ±pageWidth：折出屏幕外时折起多边形已经覆盖整页，
   * 那一帧画出来就是「整页纸背 + 阴影」，视觉上是一屏灰。
   * 官方 PageFlip 示例同样在绘制区域离开窗口时立刻停止绘制。
   */
  static settledX(forward: boolean, committed: boolean, pageWidth: number): number {
    if (forward) {
      return committed ? 0 : pageWidth;
    }
    return committed ? pageWidth : 0;
  }

  /**
   * 点关于直线的镜像（直线过 a、b 两点）。
   * 折页几何里 corner 与 touch 永远关于折线对称，所以「想让折线落在哪，
   * 就把页角关于那条线镜像过去」，触点自然就求出来了。
   */
  static mirrorAboutLine(px: number, py: number,
    ax: number, ay: number, bx: number, by: number): CurlPoint {
    const dx: number = bx - ax;
    const dy: number = by - ay;
    const lenSq: number = dx * dx + dy * dy;
    if (!Number.isFinite(lenSq) || lenSq < 1e-9) {
      return new CurlPoint(px, py);
    }
    // 投影参数 t：点 (px,py) 在直线上的最近点
    const t: number = ((px - ax) * dx + (py - ay) * dy) / lenSq;
    const footX: number = ax + t * dx;
    const footY: number = ay + t * dy;
    return new CurlPoint(2 * footX - px, 2 * footY - py);
  }

  /**
   * 提交时的收尾触点 —— 让折线正好成为「卷起侧上角 → 对侧下角」这条对角线。
   *
   * ## 为什么不是简单地把触点送到某个角
   *
   * 折线是 corner↔touch 的**垂直平分线**，所以“折线过哪”完全由触点决定。
   * 想让它过某两条角点，触点就必须是**页角关于那条线的镜像**，这个点通常落在页面外。
   *
   * 踩过的坑：我一开始直接令触点 = 左上角 (0,0)，以为垂直平分线会走对角。
   * 这只在**正方形**下成立 —— 矩形的对角线并不互相垂直平分。
   * 实测 400×800、页角 (400,800)、触点 (0,0) 时，
   * 右上角 (400,0) 到折线的有符号距离是 268（不是 0），折线根本没碰到顶边。
   *
   * ## 正确解
   *
   *   前翻：页角 (w,h)，目标折线 (w−inset, 0)—(0, h)
   *         触点 = (w,h) 关于该线的镜像，落在页面左侧外。
   *         inset = w × CURL_SETTLE_TOP_INSET_RATIO（0.15 页宽）
   *         400×800 且 inset=0 时为 (−240, 480)；inset=60 时进一步左移。
   *   回翻：页角 (0,h)，目标折线 (inset, 0)—(w, h)，对称。
   *
   * 此时折起区正好是**右下（回翻为左下）半个页面**，折线一端在右上角、
   * 另一端在左下角 —— 对应「从右上角开始」「卷到书籍的一半」「底部卷到左边」。
   *
   * ⚠️ 横屏/超宽页面下镜像点的 y 可能落到页外，而 calculate() 会把 y 夹回页内，
   *    折线就会略微偏离角点。竖屏（本应用的常态）不受影响。
   */
  static settledTouch(forward: boolean, committed: boolean,
    width: number, height: number): CurlPoint {
    if (!Number.isFinite(width) || !Number.isFinite(height) || width <= 0 || height <= 0) {
      return new CurlPoint(0, 0);
    }
    if (!committed) {
      // 取消：触点退回页角本身（此时 corner 与 touch 重合，折页自然收没）
      return new CurlPoint(forward ? width : 0, height);
    }
    // 折线上端从角点再向左（回翻则向右）收进一点
    const inset: number = width * CURL_SETTLE_TOP_INSET_RATIO;
    if (forward) {
      // 页角 (w,h) 关于「(w−inset, 0) — (0, h)」的镜像
      return PageCurlGeometry.mirrorAboutLine(width, height, width - inset, 0, 0, height);
    }
    // 回翻：页角 (0,h) 关于「(inset, 0) — (w, h)」的镜像
    return PageCurlGeometry.mirrorAboutLine(0, height, inset, 0, width, height);
  }

  /**
   * 锁定的页角 y —— 两个方向都固定在**底角**。
   *
   * 真书和 legado 的仿真翻页都是捏住右下角往上掀（回翻则从底边把上一页带回来），
   * 折角始终落在底边。之前向前翻按触点上下半屏决定顶角/底角，手指落在上半屏
   * 就会从左下角起手，观感完全不对。capturedY 保留在签名里只为兼容调用方。
   */
  static cornerY(forward: boolean, capturedY: number, pageHeight: number): number {
    return pageHeight;
  }

  /**
   * 参考项目 ReaderCurlTouchPolicy.cornerY 的分区口径（仿真2 专用）。
   * 前翻按起手 y 是否在上半屏选顶角/底角；回翻固定底角。
   */
  static cornerYSectioned(forward: boolean, capturedY: number, pageHeight: number): number {
    if (pageHeight <= 0) {
      return 0;
    }
    if (!forward) {
      return pageHeight;
    }
    return capturedY <= pageHeight / 2 ? 0 : pageHeight;
  }

  /**
   * 参考项目 ReaderCurlTouchPolicy.dragY 的分区口径（仿真2 专用）。
   * 起手落在上 1/3~1/2 时贴顶边，1/2~2/3 时贴底边，其余跟手。
   */
  static dragYSectioned(forward: boolean, capturedY: number, currentY: number,
    pageHeight: number): number {
    if (pageHeight <= 0) {
      return currentY;
    }
    if (!forward) {
      return pageHeight;
    }
    if (capturedY > pageHeight / 3 && capturedY < pageHeight / 2) {
      return 1;
    }
    if (capturedY >= pageHeight / 2 && capturedY < pageHeight * 2 / 3) {
      return pageHeight;
    }
    return currentY;
  }

  /** 参考项目 ReaderCurlTouchPolicy.programmaticY（仿真2 自动翻页起手 y） */
  static programmaticYSectioned(forward: boolean, sourceY: number, pageHeight: number): number {
    if (!forward) {
      return pageHeight;
    }
    return sourceY > pageHeight / 2 ? pageHeight * 0.9 : 1;
  }

  /** 程序化翻页时的初始触点 x */
  static programmaticX(forward: boolean, pageWidth: number): number {
    return forward ? pageWidth * 0.9 : 0;
  }
}
