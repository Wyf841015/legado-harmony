/*
 * 弹簧动效令牌 —— 第一层①「动效换弹簧曲线」的集中定义。
 *
 * 为什么不塞进 HmosTokens.ets：
 *   那是纯数据模块（测试里 Node 直接加载），curves 是 ArkUI 全局命名空间，
 *   放进去会让无 UI 环境的测试 ReferenceError —— 和 MaterialBlur.ets 同理。
 *
 * 为什么不碰翻页核心的 5 处 Curve.FastOutSlowIn：
 *   ReaderPage 的翻页靠 turnProgress 做 0→1 连续插值，而 springMotion
 *   会忽略开发者给的 duration、欠阻尼还会过冲 —— 进度越过 0/1 会导致
 *   「翻到一半停住 / 绘制越界」（settleCurl 的逐帧定时器注释有实测记录）。
 *   所以弹簧只用于「状态切换型」动效：布尔翻转、离散位移、按压反馈。
 *
 * 参数口径（response 响应秒数 / dampingFraction 阻尼比）：
 *   - 0.32 / 0.86  = 现有 BottomSheet 手感（约一次轻微回弹），局部反馈统一用它
 *   - 0.45 / 0.82  = 现有 MainTabsPage 导航条手感，稍柔
 *   dampingFraction < 1 才有回弹；文本/图标这类轻量反馈用 0.9 更克制。
 *
 * API 签名（项目 1.0.8 已编译通过、真机验证的写法）：
 *   curves.springMotion(response: number, dampingFraction: number, overlap?: number)
 *   —— 走 curves 命名空间，需 import { curves } from '@kit.ArkUI'。
 */
import { curves } from '@kit.ArkUI';

/** 局部反馈弹簧：分段指示器滑动、朗读条收起、导航按压 */
export const MOTION_SPRING_RESPONSE: number = 0.32;
export const MOTION_SPRING_DAMPING: number = 0.86;

/** 柔和弹簧：大块浮层进出（可选，导航条用） */
export const MOTION_SPRING_SOFT_RESPONSE: number = 0.45;
export const MOTION_SPRING_SOFT_DAMPING: number = 0.82;

/** 局部反馈弹簧曲线（默认手感） */
export function motionSpring(): ICurve {
  return curves.springMotion(MOTION_SPRING_RESPONSE, MOTION_SPRING_DAMPING);
}

/** 柔和弹簧曲线（大块浮层） */
export function motionSpringSoft(): ICurve {
  return curves.springMotion(MOTION_SPRING_SOFT_RESPONSE, MOTION_SPRING_SOFT_DAMPING);
}
