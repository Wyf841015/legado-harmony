/**
 * 迁移自 legado: app/src/main/java/io/legado/app/ui/widget/components/alert/AppAlertDialog.kt
 *              + app/src/main/java/io/legado/app/ui/widget/components/dialog/CustomTipDialog.kt
 *              + app/src/main/java/io/legado/app/ui/widget/dialog/WaitDialog.kt（同款「标题+正文+双按钮」骨架）
 *
 * 差异：
 *   · Compose 的 AppAlertDialog 是「四引擎分支」（Oxygen / Miuix / Mochi / Coui），鸿蒙侧没有这些
 *     主题引擎，只保留各分支的最长公共子集：标题 / 正文 / 内容插槽 / 取消 + 确认；
 *   · legado 用 `onConfirm: (() -> Unit)? = null` 表示「不渲染该按钮」，ArkTS 的 struct 成员不能
 *     是 null 回调，改成显式的 showConfirm / showDismiss 开关（语义等价：false 就不画按钮）；
 *   · confirmEnabled 语义逐字保留（表单不合法时按钮置灰，而不是点了才弹一句提示）；
 *   · Compose 的 Column(verticalScroll) 正文 → ArkUI 的 Scroll + constraintSize(maxHeight)；
 *   · 颜色全部取 theme token（surfaceContainerHigh / onSurface / onSurfaceVariant / primary /
 *     error / scrim），不出现任何硬编码色值；圆角、触控尺寸、阴影层级同样取 token。
 *
 * 用法（页面侧，两个回调由调用方决定是否关闭弹窗）：
 *
 *   private dialog: CustomDialogController = new CustomDialogController({
 *     builder: AppDialog({
 *       title: '删除书籍',
 *       message: '删除后阅读进度一并清除，且不可恢复。',
 *       destructive: true,
 *       onConfirm: () => { this.doDelete() },
 *     }),
 *     autoCancel: true,
 *     customStyle: true,   // ← 必须：CustomDialog 默认有自己的白底/圆角，customStyle 才能按本组件画
 *   })
 *
 *   this.dialog.open()
 */
import { TYPO_TITLE_S, TYPO_BODY_L } from '../theme/Typography';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  Md3ColorScheme,
  ThemeTokens,
  MD3_RADIUS_EXTRA_LARGE,
  MD3_TOUCH_TARGET_MIN,
  MD3_ELEVATION_LEVEL3,
  MD3_STATE_PRESS_OPACITY,
} from '../theme/ThemeTokens';

/** 弹窗内容内边距（vp）：Material 3 对话框的 24dp content padding */
const DIALOG_PADDING: number = 24;
/** 标题与正文之间的间距 */
const DIALOG_TITLE_GAP: number = 12;
/** 正文与按钮区之间的间距 */
const DIALOG_ACTION_GAP: number = 20;
/** 两个按钮之间的间距 */
const DIALOG_BUTTON_GAP: number = 8;
/** 弹窗宽度区间（vp）：M3 规定 dialog 宽 280~560，这里取更适合手机的 280~400 */
const DIALOG_MIN_WIDTH: number = 280;
const DIALOG_MAX_WIDTH: number = 400;
/** 正文最大高度（vp）：超出就内部滚动。
 *  不用百分比：@CustomDialog 的根容器是内容自适应高度，百分比 maxHeight 会形成循环依赖，
 *  在部分设备上被忽略或算成 0；固定 vp 更可预期（约等于 800vp 屏高的 45%）。 */
const DIALOG_BODY_MAX_HEIGHT: number = 360;
/** 字号（fp） */
const DIALOG_TITLE_FONT_SIZE: number = TYPO_TITLE_S;
const DIALOG_BODY_FONT_SIZE: number = TYPO_BODY_L;
const DIALOG_BUTTON_FONT_SIZE: number = TYPO_BODY_L;
/** 按钮圆角（vp）：M3 里文字/填充按钮用 full 胶囊 */
const DIALOG_BUTTON_RADIUS: number = MD3_TOUCH_TARGET_MIN / 2;
/** 投影不透明度：用 scrim 色叠出来的浮层阴影（M3 elevation 3 → 6vp） */
const DIALOG_SHADOW_OPACITY: number = 0.18;
/** 禁用态不透明度：M3 规范「禁用容器 onSurface @12% / 禁用内容 onSurface @38%」 */
const DIALOG_DISABLED_CONTAINER_OPACITY: number = 0.12;
const DIALOG_DISABLED_CONTENT_OPACITY: number = 0.38;

/**
 * 全局色板缓存键：P4 的主题切换把解析结果写进 AppStorage 的该键，
 * 组件在没收到显式 `colors` 时读它，从而不必每个调用点都传一遍色板。
 */
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 未显式传入色板时的兜底：优先 AppStorage 里的全局色板，否则用 MD3 亮色基准 */
function defaultColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/**
 * @CustomDialog 由框架注入的控制器。
 * 只需要 close()，所以这里用同形接口声明：.compiler 的类型集只覆盖 @ohos.* 模块层，
 * 没有 ArkUI 组件层的 `CustomDialogController` 声明（写它在本机会报 Cannot find name）。
 * 真机上框架注入的就是 CustomDialogController；若在有完整 SDK 的环境里编译，
 * 把这里的类型换成 `CustomDialogController` 即可，字段名必须是 `controller`。
 */
export interface AppDialogController {
  close(): void;
}

/** 弹窗按钮形态 */
export enum AppDialogButtonStyle {
  /** 文字按钮（取消/关闭）：primary 前景、无底 */
  TEXT = 0,
  /** 填充按钮（确认）：primary 底 + onPrimary 前景 */
  FILLED = 1,
}

/**
 * 通用确认/提示弹窗。
 *
 * 标题、正文都可省略；正文区是 @BuilderParam 插槽，默认渲染 message，
 * 传入自定义插槽即可放输入框、多选列表等内容（legado 的 CustomTipDialog 即此形态）。
 */
@CustomDialog
export struct AppDialog {
  /** 框架注入，调用方不需要赋值 */
  controller?: AppDialogController;

  /** 标题，空串则不占位 */
  title: string = '';
  /** 正文，空串则不占位（用 contentSlot 时可留空） */
  message: string = '';
  /** 确认按钮形态：FILLED = 强调填充（默认），TEXT = 纯文字（次要确认） */
  confirmStyle: AppDialogButtonStyle = AppDialogButtonStyle.FILLED;
  /** 确认按钮文案 */
  confirmText: string = '确定';
  /** 取消按钮文案 */
  dismissText: string = '取消';
  /** 是否画确认按钮 */
  showConfirm: boolean = true;
  /** 是否画取消按钮 */
  showDismiss: boolean = true;
  /** 确认按钮是否可点：false 时置灰，两者都不触发 onConfirm */
  confirmEnabled: boolean = true;
  /** 破坏性操作（删除/清空/退出）：确认按钮改用 error 配色 */
  destructive: boolean = false;
  /** 当前色板（由页面按主题解析后传入，省略则走 defaultColors()） */
  /** @Prop：主题切换时色板是「换整个对象」，普通字段只在创建时赋值一次，不会跟着变（深色下会糊成一片） */
  @Prop colors: Md3ColorScheme = defaultColors();
  /** 确认回调；弹窗自身随后关闭 */
  onConfirm: () => void = () => {
  };
  /** 取消回调；弹窗自身随后关闭 */
  onCancel: () => void = () => {
  };
  /** 内容插槽：默认渲染 message，覆盖后 message 不再重复渲染 */
  @BuilderParam contentSlot: () => void = this.defaultContent;

  /* ─────────── 以下为逻辑方法（都不叫 build，避免被检查器当成 UI 入口清空） ─────────── */

  /**
   * 全透明：逻辑方法里不能写 ArkUI 的 `Color.Transparent`（组件层枚举不在 .compiler 的类型集里），
   * 所以用 token 派生一个 0 alpha 的色值，避免出现硬编码色。
   */
  private transparent(): number {
    return Md3ColorScheme.withAlpha(this.colors.primary, 0);
  }

  /** 确认按钮是否填充形态 */
  private isFilledConfirm(): boolean {
    return this.confirmStyle === AppDialogButtonStyle.FILLED;
  }

  /** 确认按钮前景色 */
  private confirmForeground(): number {
    if (!this.confirmEnabled) {
      return Md3ColorScheme.withAlpha(this.colors.onSurface, DIALOG_DISABLED_CONTENT_OPACITY);
    }
    if (!this.isFilledConfirm()) {
      return this.destructive ? this.colors.error : this.colors.primary;
    }
    return this.destructive ? this.colors.onError : this.colors.onPrimary;
  }

  /** 确认按钮底色 */
  private confirmBackground(): number {
    if (!this.isFilledConfirm()) {
      return this.transparent();
    }
    if (!this.confirmEnabled) {
      return Md3ColorScheme.withAlpha(this.colors.onSurface, DIALOG_DISABLED_CONTAINER_OPACITY);
    }
    return this.destructive ? this.colors.error : this.colors.primary;
  }

  /** 取消按钮按下态底色（M3 state layer） */
  private dismissPressedBackground(): number {
    return Md3ColorScheme.withAlpha(this.colors.primary, MD3_STATE_PRESS_OPACITY);
  }

  /** 弹窗投影色 */
  private shadowColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.scrim, DIALOG_SHADOW_OPACITY);
  }

  /** 点确认：置灰时不响应，回调后关闭 */
  private handleConfirm(): void {
    if (!this.confirmEnabled) {
      return;
    }
    this.onConfirm();
    this.closeSelf();
  }

  /** 点取消 */
  private handleCancel(): void {
    this.onCancel();
    this.closeSelf();
  }

  /** 关闭自身：控制器由框架注入，可能为空，这里判空而不是用 ! */
  private closeSelf(): void {
    const ctl: AppDialogController | undefined = this.controller;
    if (ctl !== undefined) {
      ctl.close();
    }
  }

  /* ─────────── 以下为 UI 片段 ─────────── */

  @Builder
  defaultContent() {
    if (this.message.length > 0) {
      Text(this.message)
        .fontSize(DIALOG_BODY_FONT_SIZE)
        .fontColor(this.colors.onSurfaceVariant)
        .lineHeight(DIALOG_BODY_FONT_SIZE * 1.5)
        .width('100%')
        .textAlign(TextAlign.Start)
    }
  }

  @Builder
  actionButtons() {
    Row() {
      if (this.showDismiss) {
        Text(this.dismissText)
          .fontSize(DIALOG_BUTTON_FONT_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.primary)
          .textAlign(TextAlign.Center)
          .height(MD3_TOUCH_TARGET_MIN)
          .borderRadius(DIALOG_BUTTON_RADIUS)
          .layoutWeight(1)
          .backgroundColor(this.transparent())
          .stateStyles({
            pressed: {
              .backgroundColor(this.dismissPressedBackground()),
            },
          })
          .onClick(() => {
            this.handleCancel();
          })
      }

      if (this.showConfirm) {
        Text(this.confirmText)
          .fontSize(DIALOG_BUTTON_FONT_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.confirmForeground())
          .textAlign(TextAlign.Center)
          .height(MD3_TOUCH_TARGET_MIN)
          .borderRadius(DIALOG_BUTTON_RADIUS)
          .layoutWeight(1)
          .backgroundColor(this.confirmBackground())
          .enabled(this.confirmEnabled)
          .onClick(() => {
            this.handleConfirm();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
    }
    .width('100%')
    .margin({ top: DIALOG_ACTION_GAP })
    .justifyContent(FlexAlign.End)
  }

  build() {
    Column() {
      if (this.title.length > 0) {
        Text(this.title)
          .fontSize(DIALOG_TITLE_FONT_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .textAlign(TextAlign.Start)
          .margin({ bottom: DIALOG_TITLE_GAP })
      }

      Scroll() {
        Column() {
          this.contentSlot()
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .align(Alignment.Top)
      .scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring)
      .constraintSize({ maxHeight: DIALOG_BODY_MAX_HEIGHT })

      if (this.showDismiss || this.showConfirm) {
        this.actionButtons()
      }
    }
    .width('100%')
    .padding(DIALOG_PADDING)
    .constraintSize({ minWidth: DIALOG_MIN_WIDTH, maxWidth: DIALOG_MAX_WIDTH })
    .backgroundColor(this.colors.surfaceContainerHigh)
    .borderRadius(MD3_RADIUS_EXTRA_LARGE)
    .shadow({
      radius: MD3_ELEVATION_LEVEL3,
      color: this.shadowColor(),
      offsetX: 0,
      offsetY: 2,
    })
    // 沉浸光感（HarmonyOS 7）：弹出框 THICK；不支持材质时上面 surfaceContainerHigh 兜底。
    // ⚠ 必须排在 backgroundColor / borderRadius / shadow 这些样式属性**之后** ——
    //   官方 FAQ：systemMaterial 写在前面会导致材质优先级与预期不符。
    .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.SETTINGS_DIALOG))
  }
}
