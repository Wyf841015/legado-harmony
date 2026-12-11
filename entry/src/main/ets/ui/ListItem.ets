/**
 * 迁移自 legado: app/src/main/java/io/legado/app/ui/widget/components/settingItem/SettingItem.kt
 *              + app/src/main/java/io/legado/app/ui/widget/components/settingItem/ListSettingItem.kt
 *              + app/src/main/java/io/legado/app/ui/widget/components/settingItem/ClickableSettingItem.kt
 *
 * 差异：
 *   · Compose 的 SettingItem 是「四引擎分支 + 单选下拉 + 可展开」的巨型组件（choiceOptions /
 *     expandContent / onExpandChange / 语义 role 等）；鸿蒙第一版只保留最长公共子集：
 *     左图标 + 标题 + 副标题 + 右侧取值/箭头 + 点击/长按，其余能力通过 trailingSlot 插槽补；
 *   · Compose ListItem 的 containerColor 是 Color.Transparent，这里同样用 Color.Transparent
 *     （透明不是配色，不该造一个 token），按下态才叠 M3 state layer（onSurface @ MD3_STATE_PRESS_OPACITY）；
 *   · Compose 的 enabled=false 由 ListItemDefaults.colors() 降透明度，这里用 onSurface 38% 的
 *     前景色 + 屏蔽点击实现同一效果；
 *   · 颜色全部取 theme token（onSurface / onSurfaceVariant / primary / error / outlineVariant），
 *     尺寸取 MD3_TOUCH_TARGET_MIN（44vp 无障碍基线）与 MD3_RADIUS_*，无硬编码色值。
 *
 * 用法：
 *   ListItem({ title: '书源管理', subtitle: '3 个书源已启用', showArrow: true, onClick: () => {} })
 *   ListItem({ title: '主题', value: '跟随系统', showArrow: true, onLongClick: () => {} })
 *   // 右侧插槽含 @Link（如 NumberStepper value: $x）时必须用尾随闭包：
 *   // 写成 trailingSlot: this.fontSizeStepper 会让 builder 的 this 绑到 AppListItem，
 *   // $x 变成未定义源变量，@Link 构造抛 SyntaxError → 整个应用被系统杀掉。
 *   ListItem({ title: '字号', value: `${cfg.fontSize}` }) {
 *     this.fontSizeStepper()
 *   }
 */
import { TYPO_TITLE_S, TYPO_SUBTITLE, TYPO_BODY_L, TYPO_BODY } from '../theme/Typography';
import { HIcon } from './HarmonyIcon';
import {
  Md3ColorScheme,
  ThemeTokens,
  MD3_TOUCH_TARGET_MIN,
  MD3_RADIUS_SMALL,
  MD3_STATE_PRESS_OPACITY,
} from '../theme/ThemeTokens';

/** 左右内边距（vp）：列表项统一 16，与 M3 ListItem 的 content padding 对齐 */
const LIST_ITEM_PADDING_H: number = 16;
/** 上下内边距（vp）：留给两行文本的呼吸空间 */
const LIST_ITEM_PADDING_V: number = 10;
/** 紧凑模式纵向内边距（视觉更紧，点击热区仍靠 minHeight 兜住） */
const LIST_ITEM_PADDING_V_DENSE: number = 5;
/** 紧凑模式最小高度：44 是无障碍底线，不再往下降 */
const LIST_ITEM_DENSE_MIN_H: number = 44;
/** 图标容器尺寸（vp） */
const LIST_ITEM_ICON_SIZE: number = 32;
/** 图标字号（fp）：字形图标用 */
const LIST_ITEM_ICON_FONT_SIZE: number = TYPO_SUBTITLE;
/** 图标与文字之间的间距 */
const LIST_ITEM_ICON_GAP: number = 12;
/** 标题/副标题/取值/箭头字号（fp） */
const LIST_ITEM_TITLE_FONT_SIZE: number = TYPO_BODY_L;
const LIST_ITEM_SUBTITLE_FONT_SIZE: number = TYPO_BODY;
const LIST_ITEM_VALUE_FONT_SIZE: number = TYPO_BODY;
const LIST_ITEM_ARROW_FONT_SIZE: number = TYPO_TITLE_S;
/** 标题与副标题之间的间距 */
const LIST_ITEM_TITLE_GAP: number = 2;
/** 取值与箭头之间的间距 */
const LIST_ITEM_TRAILING_GAP: number = 4;
/** 禁用态不透明度（M3 disabled：前景 onSurface @ 38%） */
const LIST_ITEM_DISABLED_OPACITY: number = 0.38;
/** 取值文字不透明度（比副标题更弱） */
const LIST_ITEM_VALUE_OPACITY: number = 0.9;
/** 右侧取值最大宽度（vp）：过长省略，别把标题挤没 */
const LIST_ITEM_VALUE_MAX_WIDTH: number = 160;
/** 长按判定时长（ms） */
const LIST_ITEM_LONG_PRESS_DURATION: number = 500;
/** 右侧箭头字形：用 Text 而不是 SymbolGlyph，避免依赖 sys.symbol 资源是否齐全 */
const LIST_ITEM_ARROW: string = '›';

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
 * 通用列表项。
 *
 * 默认右侧渲染「取值 + 可选箭头」；传 trailingSlot 后右侧完全由调用方接管
 * （放开关、步进器、进度环等，对应 legado 的 trailingContent）。
 *
 * ⚠ 命名冲突提醒：ArkUI 内建的 `ListItem`（List 的子项）是全局组件，本组件同名。
 *   在同时需要两者的文件里请用别名导入：
 *     import { ListItem as AppListItem } from '../ui/ListItem';
 *   只在本组件里当独立行用时可以直接 `import { ListItem } from '../ui/ListItem'`。
 */
@Component
export struct AppListItem {
  /**
 * 注意（2026-12-07 修复）：所有会随父状态变化的字段都必须是 @Prop。
 * 未装饰的成员在 ArkUI 里只在「组件创建」时赋值一次，父组件重建时复用旧值——
 * 设置页「行距 1.9 倍」这类右侧数值文案曾经因此死活不刷新（滑条动了、文案不动）。
 */
/** 标题 */
  @Prop title: string = '';
  /** 副标题（第二行小字），空串不占位 */
  @Prop subtitle: string = '';
  /** 左侧图标资源；提供了就优先用图片，没有再回落到 iconText */
  iconRes?: ResourceStr;
  /** 左侧字形图标（emoji / 符号），空串则不占位 */
  @Prop iconText: string = '';
  /** HarmonyOS 7 矢量图标名；优先于 iconText（emoji 字形） */
  @Prop iconName: string = '';
  /** 图标前景色（仅字形图标生效），省略用 primary */
  iconColor?: number;
  /** 右侧取值文字（如「跟随系统」「3 个」），空串不占位 */
  @Prop value: string = '';
  /** 是否显示右侧箭头（表示点进去有下一级） */
  @Prop showArrow: boolean = false;
  /** 是否显示底部分隔线 */
  @Prop showDivider: boolean = false;
  /** 是否可交互：false 时置灰且不响应点击 */
  @Prop isEnabled: boolean = true;
  /** 破坏性条目（删除/退出）标题用 error 色 */
  @Prop destructive: boolean = false;
  /**
   * 紧凑模式（对照上游 setting.other.compactList）：
   * 纵向内边距减半、最小高度降一档，一屏多显示几行。
   * 点击热区仍保留 44vp（MD3 无障碍底线），只是视觉更紧。
   */
  @Prop dense: boolean = false;
  /** 当前色板（由页面按主题解析后传入，省略则走 defaultColors()） */
  /** @Prop：主题切换时色板是「换整个对象」，普通字段只在创建时赋值一次，不会跟着变（深色下会糊成一片） */
  @Prop colors: Md3ColorScheme = defaultColors();
  /** 点击回调 */
  onItemClick: () => void = () => {
  };
  /** 长按回调（为空也允许，只是没有长按行为） */
  onLongClick: () => void = () => {
  };
  /** 右侧自定义插槽：覆盖后 value / showArrow 不再渲染 */
  @BuilderParam trailingSlot: () => void = this.defaultTrailing;

  /** 是否被按住（用于叠 M3 state layer） */
  @State private pressed: boolean = false;

  /* ─────────── 以下为逻辑方法（都不叫 build） ─────────── */

  /** 标题颜色：破坏性用 error，禁用用 38% 前景 */
  private titleColor(): number {
    if (!this.isEnabled) {
      return Md3ColorScheme.withAlpha(this.colors.onSurface, LIST_ITEM_DISABLED_OPACITY);
    }
    return this.destructive ? this.colors.error : this.colors.onSurface;
  }

  /** 副标题/取值/箭头颜色：两级弱化 */
  private secondaryColor(): number {
    if (!this.isEnabled) {
      return Md3ColorScheme.withAlpha(this.colors.onSurfaceVariant, LIST_ITEM_DISABLED_OPACITY);
    }
    return this.colors.onSurfaceVariant;
  }

  /** 取值颜色（比副标题略强） */
  private valueColor(): number {
    return Md3ColorScheme.withAlpha(this.secondaryColor(), LIST_ITEM_VALUE_OPACITY);
  }

  /** 字形图标颜色：显式传了就用传入值，否则 primary */
  private resolvedIconColor(): number {
    const explicit: number | undefined = this.iconColor;
    if (explicit !== undefined) {
      return explicit;
    }
    return this.isEnabled ? this.colors.primary : this.secondaryColor();
  }

  /** 图标底色：primary container 的弱化态 */
  private iconBackground(): number {
    return Md3ColorScheme.withAlpha(this.colors.primaryContainer, 0.6);
  }

  /** 按下态底色（M3 state layer） */
  private pressedColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.onSurface, MD3_STATE_PRESS_OPACITY);
  }

  /** 是否有左侧图标位 */
  private hasLeading(): boolean {
    return this.iconRes !== undefined || this.iconText.length > 0 || this.iconName.length > 0;
  }

  /** 是否有右侧取值位 */
  private hasValue(): boolean {
    return this.value.length > 0;
  }

  /**
   * 无障碍朗读文本。
   *
   * 只读「标题，副标题，取值」三段。不写这个的话，读屏器会把 Column 里的每个
   * Text、右侧箭头、图标 emoji 逐个念一遍（"书源管理" "3 个已启用" ">"），
   * 一个设置项要滑三次才能略过。
   */
  private a11yText(): string {
    const parts: string[] = [];
    if (this.title.length > 0) {
      parts.push(this.title);
    }
    if (this.subtitle.length > 0) {
      parts.push(this.subtitle);
    }
    if (this.hasValue()) {
      parts.push(this.value);
    }
    if (!this.isEnabled) {
      parts.push('不可用');
    }
    return parts.join('，');
  }

  /** 触控状态位：按下叠 state layer，抬起/取消清掉 */
  private updatePressed(pressed: boolean): void {
    if (!this.isEnabled) {
      return;
    }
    this.pressed = pressed;
  }

  /** 点击：禁用时吞掉 */
  private handleClick(): void {
    if (!this.isEnabled) {
      return;
    }
    this.onItemClick();
  }

  /** 长按：禁用时吞掉 */
  private handleLongClick(): boolean {
    if (!this.isEnabled) {
      return false;
    }
    this.onLongClick();
    return true;
  }

  /* ─────────── 以下为 UI 片段 ─────────── */

  @Builder
  leadingView() {
    if (this.iconName.length > 0) {
      // HarmonyOS 7：矢量图标，不用 Unicode 字形。底色/尺寸与旧 iconText 版保持一致。
      Stack() {
        HIcon({ name: this.iconName, iconSize: LIST_ITEM_ICON_SIZE * 0.78,
          color: this.resolvedIconColor() })
      }
      .width(LIST_ITEM_ICON_SIZE)
      .height(LIST_ITEM_ICON_SIZE)
      .borderRadius(MD3_RADIUS_SMALL)
      .backgroundColor(this.iconBackground())
      .margin({ right: LIST_ITEM_ICON_GAP })
    } else if (this.iconRes !== undefined) {
      Image(this.iconRes)
        .width(LIST_ITEM_ICON_SIZE)
        .height(LIST_ITEM_ICON_SIZE)
        .objectFit(ImageFit.Contain)
        .fillColor(this.resolvedIconColor())
        .margin({ right: LIST_ITEM_ICON_GAP })
    } else {
      Text(this.iconText)
        .fontSize(LIST_ITEM_ICON_FONT_SIZE)
        .fontColor(this.resolvedIconColor())
        .textAlign(TextAlign.Center)
        .width(LIST_ITEM_ICON_SIZE)
        .height(LIST_ITEM_ICON_SIZE)
        .borderRadius(MD3_RADIUS_SMALL)
        .backgroundColor(this.iconBackground())
        .margin({ right: LIST_ITEM_ICON_GAP })
    }
  }

  @Builder
  defaultTrailing() {
    Row() {
      if (this.hasValue()) {
        Text(this.value)
          .fontSize(LIST_ITEM_VALUE_FONT_SIZE)
          .fontColor(this.valueColor())
          .textAlign(TextAlign.End)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: LIST_ITEM_VALUE_MAX_WIDTH })
      }
      if (this.showArrow) {
        HIcon({ name: 'chevron', iconSize: 18, color: this.secondaryColor() })
          .margin({ left: this.hasValue() ? LIST_ITEM_TRAILING_GAP : 0 })
      }
    }
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Column() {
      Row() {
        if (this.hasLeading()) {
          this.leadingView()
        }

        Column() {
          Text(this.title)
            .fontSize(LIST_ITEM_TITLE_FONT_SIZE)
            .fontColor(this.titleColor())
            .width('100%')
            .textAlign(TextAlign.Start)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })

          if (this.subtitle.length > 0) {
            Text(this.subtitle)
              .fontSize(LIST_ITEM_SUBTITLE_FONT_SIZE)
              .fontColor(this.secondaryColor())
              .width('100%')
              .textAlign(TextAlign.Start)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: LIST_ITEM_TITLE_GAP })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        this.trailingSlot()
      }
      .width('100%')
      .constraintSize({ minHeight: this.dense ? LIST_ITEM_DENSE_MIN_H : MD3_TOUCH_TARGET_MIN })
      .padding({
        left: LIST_ITEM_PADDING_H,
        right: LIST_ITEM_PADDING_H,
        top: this.dense ? LIST_ITEM_PADDING_V_DENSE : LIST_ITEM_PADDING_V,
        bottom: this.dense ? LIST_ITEM_PADDING_V_DENSE : LIST_ITEM_PADDING_V,
      })
      .alignItems(VerticalAlign.Center)
      .backgroundColor(this.pressed ? this.pressedColor() : Color.Transparent)
      // HarmonyOS 7：禁用态交给组件本身，五态反馈统一走 stateStyles。
      // pressed 用 opacity（与上面 onTouch 的 backgroundColor 不冲突），
      // 值是属性对象而不是链式修饰符。
      .enabled(this.isEnabled)
      .stateStyles({
        pressed: { opacity: 0.6 },
        disabled: { opacity: 0.4 }
      })
      .accessibilityDescription(this.title)
      // 第一梯队：与卡片/分段控件同一套原生按压反馈。列表项面积大，用 LIGHT + 0.98
      // （比按钮的 0.94~0.96 更轻），缩放是绘制变换不改布局；与下方 onTouch 的
      // state layer 背景色、LongPressGesture 长按多选三者互不冲突（守卫测试已锁定）。
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
      .onClick(() => {
        this.handleClick();
      })
      .gesture(
        LongPressGesture({ repeat: false, duration: LIST_ITEM_LONG_PRESS_DURATION })
          .onAction(() => {
            this.handleLongClick();
          })
      )
      .onTouch((event: TouchEvent) => {
        if (event.type === TouchType.Down) {
          this.updatePressed(true);
        } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
          this.updatePressed(false);
        }
      })
    }
    .width('100%')
    .border({
      width: { bottom: this.showDivider ? 1 : 0 },
      color: this.colors.outlineVariant,
    })
    // 整项作为一个无障碍节点：读屏一次性念完「标题，副标题，取值」，
    // 而不是把里面每个 Text / 箭头 / 图标逐个念
    .accessibilityGroup(true)
    .accessibilityText(this.a11yText())
  }
}
