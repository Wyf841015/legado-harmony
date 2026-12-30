/**
 * 应用顶栏统一组件层（HarmonyOS 7 UI 规范收口，2026-12-29）。
 *
 * 背景：此前 41 个页面各自声明 `const CIRCLE_BTN_SIZE = 44`、72 个顶栏 @Builder
 * 重复实现按钮热区/图标尺寸/按压态/无障碍描述，任何规范调整都要改几十个文件，
 * 且容易出现标题被右侧操作挤折行、按压反馈缺失等问题。
 *
 * 本文件是全应用顶栏的**唯一数值与交互来源**：
 *   · TOP_BAR_BTN_SIZE = 44vp（= HMOS_TOUCH_TARGET_MIN，无障碍触控基线）
 *   · TOP_BAR_ICON_SIZE = 22vp（顶栏图标唯一视觉尺寸）
 *   · HIconButton：44vp 圆形按钮 + 22vp HIcon + 按压态 + 无障碍描述
 *   · HTextAction：14fp 文字操作（保留导出以兼容历史调用；顶栏已全量收敛为图标按钮）
 *   · AppTopBar：自绘标题栏（返回 + 单行省略标题 + 右侧操作插槽 + 沉浸光感材质）
 *
 * 设计约束（2026-12-30 全应用顶栏收口）：
 *   · 一级页左侧不出现返回；二级页必须有明确返回
 *   · 标题 layoutWeight(1) + maxLines(1) + Ellipsis，绝不被右侧操作挤成两行
 *   · 右侧操作最多 3 个，超出用「更多」动作菜单收敛；Row 统一 space: 4，右侧留 16vp
 *   · 同一顶栏的操作一律 44vp 高、透明底，禁止「透明底圆钮 + 实底主色 FAB」混排
 *   · 全图标体系：顶栏不再出现文字按钮，全部为 HIconButton；description 必传中文语义
 *   · 颜色语义：主操作（add 新建 / check 保存完成）用 primary；返回/更多/搜索/刷新等常规图标用 onSurface
 *   · 「更多」一律用 name: 'more' 的 HIconButton（22vp 三点图标），不再用文字「更多」
 *   · 颜色全部由调用方按当前 Md3ColorScheme 传入，组件不写死色值
 */
import { router } from '@kit.ArkUI';
import { HIcon } from './HarmonyIcon';
import { Md3ColorScheme, ThemeTokens, MD3_STATE_PRESS_OPACITY } from '../theme/ThemeTokens';
import {
  HMOS_FONT_PRIMARY_LIGHT, HMOS_FONT_BODY_M, HMOS_FONT_TITLE_S,
  HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN, HMOS_MARGIN_SIDE,
  HMOS_RADIUS_FULL
} from '../theme/HmosTokens';
import { GlassScene } from '../theme/ImmersiveMaterialConfig';
import { MaterialPrefs } from '../theme/MaterialPrefs';
import { blurStyleFor } from '../theme/MaterialBlur';

/** 顶栏圆形按钮唯一尺寸（44vp，满足 44vp 最小触控热区） */
export const TOP_BAR_BTN_SIZE: number = HMOS_TOUCH_TARGET_MIN;
/** 顶栏图标唯一视觉尺寸（22vp） */
export const TOP_BAR_ICON_SIZE: number = 22;

function defaultColors(): Md3ColorScheme {
  return ThemeTokens.forDark(false);
}

/** 标准顶栏圆形图标按钮：44vp 透明底 + 22vp HIcon + 按压态 + 无障碍描述 */
@Component
export struct HIconButton {
  /** HIcon 名称（见 ui/HarmonyIcon.ets ICON_PATHS） */
  @Prop name: string = 'back';
  /** 图标颜色（number，与 Md3ColorScheme 字段一致）：主操作 primary，常规 onSurface */
  @Prop iconColor: ResourceColor = HMOS_FONT_PRIMARY_LIGHT;
  /** 按钮底色，顶栏一律保持透明（保留属性以兼容特殊扩展场景） */
  @Prop bgColor: ResourceColor = Color.Transparent;
  /** 无障碍描述（必传：纯图标按钮必须能被读屏识别） */
  @Prop description: string = '';
  /** 是否禁用 */
  @Prop isEnabled: boolean = true;
  /**
   * 是否作为 DropDownMenu 的触发区（默认 false）。
   * true 时渲染为非 Button 的展示型 Stack，不注册 onClick，
   * 让点击透传给外层 Stack.bindMenu——否则内层 Button 会消费点击，下拉菜单弹不出来。
   */
  @Prop menuTrigger: boolean = false;
  /** 点击动作 */
  onTap: () => void = () => {};

  build() {
    if (this.menuTrigger) {
      Stack() {
        HIcon({ name: this.name, iconSize: TOP_BAR_ICON_SIZE, color: this.iconColor })
      }
      .width(TOP_BAR_BTN_SIZE)
      .height(TOP_BAR_BTN_SIZE)
      .borderRadius(HMOS_RADIUS_FULL)
      .backgroundColor(this.bgColor)
      .enabled(this.isEnabled)
      .accessibilityDescription(this.description.length > 0 ? this.description : this.name)
      .stateStyles({
        pressed: { opacity: 1 - MD3_STATE_PRESS_OPACITY },
        disabled: { opacity: 0.4 }
      })
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
      .hoverEffect(HoverEffect.Highlight)
    } else {
      Button({ type: ButtonType.Circle }) {
        HIcon({ name: this.name, iconSize: TOP_BAR_ICON_SIZE, color: this.iconColor })
      }
      .width(TOP_BAR_BTN_SIZE)
      .height(TOP_BAR_BTN_SIZE)
      .borderRadius(HMOS_RADIUS_FULL)
      .backgroundColor(this.bgColor)
      .enabled(this.isEnabled)
      .accessibilityDescription(this.description.length > 0 ? this.description : this.name)
      .stateStyles({
        pressed: { opacity: 1 - MD3_STATE_PRESS_OPACITY },
        disabled: { opacity: 0.4 }
      })
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
      .onClick((): void => {
        this.onTap();
      })
    }
  }
}

/** 标准顶栏文字操作：14fp primary、44vp 热区、无底色 */
@Component
export struct HTextAction {
  @Prop label: string = '';
  @Prop textColor: ResourceColor = HMOS_FONT_PRIMARY_LIGHT;
  @Prop description: string = '';
  @Prop isEnabled: boolean = true;
  onTap: () => void = () => {};

  build() {
    Text(this.label)
      .fontSize(HMOS_FONT_BODY_M)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.textColor)
      .height(TOP_BAR_BTN_SIZE)
      .padding({ left: 10, right: 10 })
      .enabled(this.isEnabled)
      .accessibilityDescription(this.description.length > 0 ? this.description : this.label)
      .stateStyles({
        pressed: { opacity: 1 - MD3_STATE_PRESS_OPACITY },
        disabled: { opacity: 0.4 }
      })
      .onClick((): void => {
        this.onTap();
      })
  }
}

/** 自绘标题栏：用于不适合 Navigation().title() 的页面，统一返回、标题与材质 */
@Component
export struct AppTopBar {
  @Prop title: string = '';
  @Prop showBack: boolean = true;
  @Prop colors: Md3ColorScheme = defaultColors();
  @Prop backDescription: string = '返回上一页';
  onBack: () => void = () => {
    router.back();
  };
  @BuilderParam menus: () => void = this.emptyMenus;

  @Builder
  emptyMenus() {}

  /** 底色亮度 < 0.3 视为深色主题（Md3ColorScheme 不带 isDark 标志，按实际底色自算） */
  private isDarkScheme(): boolean {
    const c: number = this.colors.surface;
    const r: number = (c >> 16) & 0xFF;
    const g: number = (c >> 8) & 0xFF;
    const b: number = c & 0xFF;
    return (r + g + b) / 3 / 255 < 0.3;
  }

  build() {
    Row() {
      if (this.showBack) {
        HIconButton({
          name: 'back',
          iconColor: this.colors.onSurface,
          description: this.backDescription,
          onTap: (): void => {
            this.onBack();
          }
        })
      }
      Text(this.title)
        .fontSize(HMOS_FONT_TITLE_S)
        .fontColor(this.colors.onSurface)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
        .margin({ left: this.showBack ? 0 : HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
      this.menus()
    }
    .width('100%')
    .height(HMOS_TITLE_BAR_HEIGHT)
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
    .backgroundColor(this.colors.surface)
    // 自绘 Row 不在 systemMaterial 作用域内，走项目统一的组件级毛玻璃映射 + 底色兜底
    .backgroundBlurStyle(blurStyleFor(GlassScene.APP_TOP_BAR, MaterialPrefs.current()), {
      colorMode: this.isDarkScheme() ? ThemeColorMode.DARK : ThemeColorMode.LIGHT,
      scale: 1.0
    })
    .accessibilityDescription(`${this.title} 标题栏`)
  }
}
