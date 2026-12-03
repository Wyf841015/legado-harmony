/**
 * 迁移自 legado: app/src/main/java/io/legado/app/utils/ToastUtils.kt
 *              + ui/widget/components/coui/CouiControls.kt（顶部胶囊提示的形态）
 *
 * 差异：
 *   · Android 的 Toast 只有 LENGTH_SHORT(≈2000ms) / LENGTH_LONG(≈3500ms) 两档，
 *     位置靠 Toast.setGravity(Gravity.CENTER) 改；鸿蒙 promptAction.showToast 用
 *     duration + alignment 表达同一意图：
 *       - 时长区间是 [1500, 10000] ms，小于 1500 会被系统回落到默认值，所以 SHORT 取 1500；
 *       - 居中要设 alignment=Alignment.Center（此时 bottom 不生效）；
 *   · Android 侧 ToastUtils 是全局单例 + 主线程 Handler，鸿蒙侧 showToast 由 UI 框架排队，
 *     不需要自己维护队列，因此这里只做参数归一 + 异常兜底；
 *   · ArkUI 侧没有 Toast.setText 复用实例的概念，统一走静态方法。
 *
 * 注意：promptAction 是「模块级」单例，多窗口/多 UIContext 场景应传自己的 UI 上下文，
 * 用 ToastHelper.showWith(this.getUIContext(), ...)。
 *
 * 配色：不传 colorScheme 时保持系统默认气泡（跟随系统深浅色）；传了就用 MD3 的
 * inverseSurface / inverseOnSurface（Material 的 Snackbar 语义色）自己画，颜色全部来自 theme token。
 */
import promptAction from '@ohos.promptAction';
import { Md3ColorScheme } from '../theme/ThemeTokens';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';

/** 提示时长（ms）：ArkUI 有效区间 [1500, 10000] */
export enum ToastDuration {
  /** 短提示 1.5s（Android Toast.LENGTH_SHORT 的鸿蒙等价下限） */
  SHORT = 1500,
  /** 长提示 3.5s（Android Toast.LENGTH_LONG 的等价时长） */
  LONG = 3500,
}

/**
 * 居中提示的对齐取值：等价 ArkUI 全局枚举 `Alignment.Center`。
 * 为什么用数值：.compiler 的类型集只覆盖 @ohos.* 模块层，没有 ArkUI 组件层的枚举声明，
 * 直接写 `Alignment.Center` 会 Cannot find name；Alignment 本身是数值枚举
 * （TopStart=0, Top=1, TopEnd=2, Start=3, Center=4, End=5, BottomStart=6, Bottom=7, BottomEnd=8），
 * 因此常量 4 在真机上与 Alignment.Center 完全等价。
 */
const ALIGNMENT_CENTER: number = 4;

/** 默认提示距底距离（vp）：避开底部导航条，与 promptAction 默认值一致 */
const TOAST_DEFAULT_BOTTOM: string = '80vp';

/** 轻提示可选参数 */
export interface ToastOptions {
  /** 停留时长（ms），小于 1500 或大于 10000 会被本封装夹到区间内 */
  duration?: number;
  /** true = 屏幕居中（等价 Android 的 Gravity.CENTER），此时 bottom 不生效 */
  center?: boolean;
  /** 距底部距离，形如 '120vp'；center 为 true 时忽略 */
  bottom?: string;
  /**
   * 自定义气泡配色：传了就取它的 inverseSurface / inverseOnSurface（M3 Snackbar 语义色）。
   * 不传则用系统默认气泡样式；注意两者叠加背景模糊的行为差异——
   * 若真机上出现「实色底 + 模糊」的怪相，把 backgroundColor 去掉或显式关掉 backgroundBlurStyle。
   */
  colorScheme?: Md3ColorScheme;
}

/**
 * 轻提示封装。
 *
 *   ToastHelper.short('已加入书架')
 *   ToastHelper.long('书源校验失败：3 个书源无响应')
 *   ToastHelper.center('已复制')                       // 居中，短
 *   ToastHelper.show('正在解析', { duration: 2500, bottom: '120vp' })
 *   ToastHelper.showWith(this.getUIContext(), '完成')   // 指定 UI 上下文
 */
export class ToastHelper {
  /** 短提示 */
  static short(message: string): void {
    const options: ToastOptions = { duration: ToastDuration.SHORT };
    ToastHelper.show(message, options);
  }

  /** 长提示 */
  static long(message: string): void {
    const options: ToastOptions = { duration: ToastDuration.LONG };
    ToastHelper.show(message, options);
  }

  /** 居中提示（默认短） */
  static center(message: string, duration: number = ToastDuration.SHORT): void {
    const options: ToastOptions = { duration: duration, center: true };
    ToastHelper.show(message, options);
  }

  /** 通用入口：options 省略时等价 short */
  static show(message: string, options?: ToastOptions): void {
    const opt: promptAction.ShowToastOptions = ToastHelper.buildOptions(message, options);
    if (opt.message === '') {
      return;
    }
    try {
      promptAction.showToast(opt);
    } catch (err) {
      // 非 UI 线程/无窗口时 showToast 会抛，提示失败不该打断业务流程
      console.error(`ToastHelper.show failed: ${JSON.stringify(err)}`);
    }
  }

  /** 指定 UIContext 的入口：多窗口、弹窗内、分屏场景用它，避免提示跑到错误的窗口 */
  static showWith(context: UIContext, message: string, options?: ToastOptions): void {
    const opt: promptAction.ShowToastOptions = ToastHelper.buildOptions(message, options);
    if (opt.message === '') {
      return;
    }
    try {
      context.getPromptAction().showToast(opt);
    } catch (err) {
      console.error(`ToastHelper.showWith failed: ${JSON.stringify(err)}`);
    }
  }

  /** 把调用方参数归一成 ShowToastOptions（空消息返回 message='' 供调用方早退） */
  private static buildOptions(message: string, options?: ToastOptions): promptAction.ShowToastOptions {
    const text: string = message.length > 0 ? message : '';
    const duration: number = ToastHelper.clampDuration(
      options === undefined || options.duration === undefined ? ToastDuration.SHORT : options.duration);
    const center: boolean = options !== undefined && options.center === true;
    if (center) {
      const centered: promptAction.ShowToastOptions = {
        message: text,
        duration: duration,
        alignment: ALIGNMENT_CENTER,
      };
      ToastHelper.applyScheme(centered, options);
      ToastHelper.applyMaterial(centered);
      return centered;
    }
    const bottom: string = options === undefined || options.bottom === undefined
      ? TOAST_DEFAULT_BOTTOM
      : options.bottom;
    const normal: promptAction.ShowToastOptions = {
      message: text,
      duration: duration,
      bottom: bottom,
    };
    ToastHelper.applyScheme(normal, options);
    ToastHelper.applyMaterial(normal);
    return normal;
  }

  /**
   * Toast 挂沉浸光感（SNACK_BAR 场景）。
   *
   * Toast 是「弹窗类接口」——沉浸光感对它在**全页面**生效，不受
   * 「只在 Navigation 标题栏 / Tabs 底部页签栏」那条范围限制，
   * 是本应用里最省事的一块真·液态玻璃。
   *
   * 注意：材质拿不到（设备不支持 / 用户关开关 / 低算力）时 materialFor 返回
   * undefined，等价于不设置该字段，payload 里已有的 backgroundColor 继续兜底。
   */
  private static applyMaterial(options: promptAction.ShowToastOptions): void {
    const material = ImmersiveMaterialConfig.materialFor(GlassScene.SNACK_BAR);
    if (material !== undefined) {
      options.systemMaterial = material;
    }
  }

  /** 调用方给了色板才覆盖系统气泡配色（颜色全部来自 token） */
  private static applyScheme(options: promptAction.ShowToastOptions, callOptions?: ToastOptions): void {
    if (callOptions === undefined) {
      return;
    }
    const scheme: Md3ColorScheme | undefined = callOptions.colorScheme;
    if (scheme === undefined) {
      return;
    }
    options.backgroundColor = scheme.inverseSurface;
    options.textColor = scheme.inverseOnSurface;
  }

  /** 夹到 ArkUI 的有效区间，避免传 0 或超长值被系统静默改写 */
  private static clampDuration(duration: number): number {
    if (duration < ToastDuration.SHORT) {
      return ToastDuration.SHORT;
    }
    if (duration > 10000) {
      return 10000;
    }
    return Math.floor(duration);
  }
}
