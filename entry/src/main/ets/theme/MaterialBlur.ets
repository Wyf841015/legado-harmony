/*
 * 材质档位 → 通用毛玻璃样式（backgroundBlurStyle）的映射。
 *
 * 为什么单独成文件、不塞进 ImmersiveMaterialConfig：
 *   后者是纯数据模块（测试里用 Node 直接加载，没有 ArkUI 全局），
 *   而 BlurStyle 是 ArkUI 的全局枚举，放进去会让它在无 UI 环境下 ReferenceError。
 *
 * 为什么需要这条链路（本轮真机排查结论）：
 *   systemMaterial（沉浸光感）只对「系统作用域」的容器生效 —— Navigation 标题栏、
 *   弹窗/半模态/菜单、Tabs 底部页签栏、Slider/Toggle 等。而本项目自绘的悬浮胶囊、
 *   阅读页浮层、材质预览条都不在作用域内，系统会静默忽略（`Material inactive:
 *   out of scope`）。这些位置要「看得见的玻璃」只能走 backgroundBlurStyle。
 *
 *   更要紧的一点：Navigation 标题栏的材质**背后是窗口底色**（页面内容并不从标题栏
 *   下面穿过），所以无论把档位调到多厚，顶栏看上去都和纯色一样 —— 这正是用户反馈
 *   「界面材质看不出效果」的根因。真正能体现档位差异的是「内容从下面穿过」的浮层，
 *   也就是这里用 backgroundBlurStyle 的那几处。
 */
import {
  MaterialTone, MaterialGlobalConfig, ImmersiveMaterialConfig, GlassScene
} from './ImmersiveMaterialConfig';

/** 档位 → 组件级毛玻璃（五档与系统 ImmersiveStyle 一一对应） */
export function blurStyleOf(tone: MaterialTone): BlurStyle {
  switch (tone) {
    case MaterialTone.ULTRA_THIN:
      return BlurStyle.COMPONENT_ULTRA_THIN;
    case MaterialTone.THIN:
      return BlurStyle.COMPONENT_THIN;
    case MaterialTone.THICK:
      return BlurStyle.COMPONENT_THICK;
    case MaterialTone.ULTRA_THICK:
      return BlurStyle.COMPONENT_ULTRA_THICK;
    default:
      return BlurStyle.COMPONENT_REGULAR;
  }
}

/**
 * 该部位此刻该用的毛玻璃样式。
 * 材质被关掉 / 设备不支持 / 低算力被策略关时返回 BlurStyle.NONE ——
 * 调用方此时应把底色补成不透明（否则会变成「一层半透明脏底」）。
 */
export function blurStyleFor(scene: GlassScene, global?: MaterialGlobalConfig): BlurStyle {
  if (!ImmersiveMaterialConfig.enabled(scene, global)) {
    return BlurStyle.NONE;
  }
  return blurStyleOf(ImmersiveMaterialConfig.resolveTone(scene, global));
}

/** 该部位此刻是否会真的出现玻璃（调用方据此决定底色透明度） */
export function glassOn(scene: GlassScene, global?: MaterialGlobalConfig): boolean {
  return ImmersiveMaterialConfig.enabled(scene, global);
}
