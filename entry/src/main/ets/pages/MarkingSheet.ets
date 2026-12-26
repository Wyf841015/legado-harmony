/**
 * 划线/笔记编辑面板（GAP-P0-02 的文本选择菜单 → GAP-P0-03 的写入链）
 *
 * 对照上游 `ui/book/read/MarkingSheet.kt`。
 *
 * ── 为什么做成可嵌入的 @Component 而不是路由页 ──
 * 上游是 ModalBottomSheet（同一个阅读页上的浮层），不是独立 Activity。
 * 本工程也用浮层：嵌在 ReaderPage 的 Stack 里，靠 `show` 控制显隐，
 * 不占路由、不打断阅读位置（切页会丢分页状态）。
 *
 * ── 交互口径 ──
 *   · 7 个效果色块（实线/波浪/虚线/删除线/荧光/背景/字体色），选中态加边框
 *   · 备注输入框（可空 —— 空就是纯划线）
 *   · 保存 / 删除（编辑已有标记时才出现）/ 取消
 *   · 未选中文本时保存按钮置灰，不给「点了没反应」
 */

import { TYPO_BODY_L, TYPO_CAPTION } from '../theme/Typography';
import { Md3ColorScheme, ThemeTokens, MD3_TOUCH_TARGET_MIN, MD3_RADIUS_EXTRA_LARGE } from '../theme/ThemeTokens';
import { SemanticColors } from '../theme/SemanticColors';
import { PresetPalettes } from '../theme/PresetPalettes';
import {
  MARK_SOLID, MARKING_EFFECTS, MARKING_DEFAULT_COLOR,
  effectToStyle, styleDisplayColor,
} from '../core/MarkingModels';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_SUBTITLE_L,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD, HMOS_RADIUS_FULL, HMOS_RADIUS_SHEET, HMOS_RADIUS_SMALL,
  HMOS_RADIUS_TAG, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';;

/** 全局色板缓存键（与 BottomSheet / 各页面保持一致） */
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 未显式传入色板时的兜底：优先 AppStorage 里的全局色板 */
function defaultColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 面板高度（vp） */
const SHEET_HEIGHT: number = 420;
/** 色块尺寸与间距 */
const SWATCH_SIZE: number = 40;
const SWATCH_GAP: number = 10;
const SWATCH_RING_WIDTH: number = 2;
/** 选中态外圈留白 */
const SWATCH_RING_PADDING: number = 3;
/** 备注输入框高度 */
const NOTE_INPUT_HEIGHT: number = 88;
/** 标题字号 */
const TITLE_FONT_SIZE: number = TYPO_BODY_L;
/** 小字号 */
const SMALL_FONT_SIZE: number = TYPO_CAPTION;

/**
 * 可选的标记颜色：色板已收口到 theme/PresetPalettes（页面不再写死颜色字面量）。
 * 保留同名导出给旧调用方引用。
 */
export const MARKING_PALETTE: number[] = PresetPalettes.markingPalette();

@Component
export struct MarkingSheet {
  /** 是否显示 */
  @Prop show: boolean = false;
  /** 当前选中的效果 */
  @Prop effect: string = MARK_SOLID;
  /** 当前选中的颜色 */
  @Prop color: number = MARKING_DEFAULT_COLOR;
  /** 备注文本 */
  @Prop note: string = '';
  /** 选中的正文（展示用，过长会截断） */
  @Prop selectedText: string = '';
  /** 是否在编辑已有标记（决定删按钮显不显示、标题文案） */
  @Prop isEditing: boolean = false;
  /** 是否正在保存（置灰按钮，防重复点） */
  @Prop busy: boolean = false;

  /** 选中效果回调 */
  onEffect: (effect: string) => void = () => {
  };
  /** 选中颜色回调 */
  onColor: (color: number) => void = () => {
  };
  /** 备注变化回调 */
  onNoteChange: (note: string) => void = () => {
  };
  /** 保存 */
  onSave: () => void = () => {
  };
  /** 删除（仅编辑态） */
  onDelete: () => void = () => {
  };
  /** 关闭 */
  onClose: () => void = () => {
  };

  /** 色板：绑定 AppStorage 响应式刷新（组件常驻阅读页，普通字段/@Prop 默认值只在创建时取一次快照） */
  @StorageLink(APP_COLOR_SCHEME_KEY) colors: Md3ColorScheme = defaultColors();

  /** 效果中文名 */
  private effectLabel(e: string): string {
    if (e === 'wave') {
      return '波浪线';
    }
    if (e === 'dashed') {
      return '虚线';
    }
    if (e === 'strike') {
      return '删除线';
    }
    if (e === 'highlight') {
      return '荧光';
    }
    if (e === 'bg') {
      return '背景色';
    }
    if (e === 'text') {
      return '字体色';
    }
    return '实线';
  }

  /** 色块在预览里用的展示色：背景/字体效果要按效果换算，否则色块颜色会误导 */
  private swatchColor(c: number): number {
    return styleDisplayColor(effectToStyle(this.effect, c));
  }

  /** 单个色块 */
  @Builder
  swatch(c: number) {
    Stack() {
      Circle()
        .width(SWATCH_SIZE - SWATCH_RING_PADDING * 2)
        .height(SWATCH_SIZE - SWATCH_RING_PADDING * 2)
        .fill(this.effect === 'text' ? this.colors.surface : c)
        .stroke(c)
        .strokeWidth(this.effect === 'text' ? 3 : 0)
    }
    .width(SWATCH_SIZE)
    .height(SWATCH_SIZE)
    .borderRadius(SWATCH_SIZE / 2)
    .border({
      width: this.color === c ? SWATCH_RING_WIDTH : 0,
      color: this.colors.primary,
    })
    .onClick(() => {
      this.onColor(c);
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  build() {
    if (this.show) {
      Stack({ alignContent: Alignment.Bottom }) {
        // 遮罩
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(SemanticColors.modalScrim(ThemeTokens.current()))
          .onClick(() => {
            this.onClose();
          })

        // 面板
        Column() {
          // 把手
          Row()
            .width(32)
            .height(4)
            .borderRadius(HMOS_RADIUS_FULL)
            .backgroundColor(this.colors.onSurfaceVariant)
            .opacity(0.4)
            .margin({ top: 8, bottom: 6 })

          // 标题
          Row() {
            Text(this.isEditing ? '编辑标记' : '添加标记')
              .fontSize(TITLE_FONT_SIZE)
              .fontColor(this.colors.onSurface)
              .layoutWeight(1)
            Text('关闭')
              .fontSize(SMALL_FONT_SIZE)
              .fontColor(this.colors.onSurfaceVariant)
              .height(MD3_TOUCH_TARGET_MIN)
              .padding({ left: 8, right: 8 })
              .onClick(() => {
                this.onClose();
              })
              .hoverEffect(HoverEffect.Highlight)
          }
          .width('100%')
          .padding({ left: 16, right: 16 })

          // 选中文本预览
          if (this.selectedText.length > 0) {
            Text(`「${this.selectedText.length > 40
              ? this.selectedText.substring(0, 40) + '…' : this.selectedText}」`)
              .fontSize(SMALL_FONT_SIZE)
              .fontColor(this.colors.onSurfaceVariant)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .padding({ left: 16, right: 16, top: 8 })
          }

          // 效果选择
          Row({ space: 8 }) {
            ForEach(MARKING_EFFECTS, (e: string) => {
              Text(this.effectLabel(e))
                .fontSize(SMALL_FONT_SIZE)
                .fontColor(this.effect === e ? this.colors.onPrimary : this.colors.onSurfaceVariant)
                .backgroundColor(this.effect === e ? this.colors.primary : this.colors.surfaceContainerHigh)
                .height(30)
                .padding({ left: 10, right: 10 })
                .borderRadius(HMOS_RADIUS_FULL)
                .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .onClick(() => {
                  this.onEffect(e);
                })
                .hoverEffect(HoverEffect.Highlight)
            }, (e: string) => `mk-eff-${e}`)
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 10 })
          .justifyContent(FlexAlign.Start)

          // 颜色选择
          Row({ space: SWATCH_GAP }) {
            ForEach(MARKING_PALETTE, (c: number) => {
              this.swatch(c)
            }, (c: number) => `mk-color-${c}`)
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 12 })
          .justifyContent(FlexAlign.Start)

          // 备注
          TextArea({ text: this.note, placeholder: '写点笔记（可留空，留空就是纯划线）' })
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .placeholderColor(this.colors.onSurfaceVariant)
            .backgroundColor(this.colors.surfaceContainerHigh)
            // 输入框归 SMALL(8) 档：官方圆角阶梯只有 0/4/8/16/20/32/999，12 不在其中。
            // 12 原本介于"图片 8"与"卡片 16"之间，没有语义依据。
            .borderRadius(HMOS_RADIUS_SMALL)
            .height(NOTE_INPUT_HEIGHT)
            .width('100%')
            .margin({ top: 12 })
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .onChange((v: string) => {
              this.onNoteChange(v);
            })

          // 按钮
          Row({ space: 10 }) {
            if (this.isEditing) {
              Text('删除')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.colors.error)
                .height(MD3_TOUCH_TARGET_MIN)
                .padding({ left: 16, right: 16 })
                .borderRadius(HMOS_RADIUS_BUTTON)
                .border({ width: 1, color: this.colors.error })
                .onClick(() => {
                  this.onDelete();
                })
                .hoverEffect(HoverEffect.Highlight)
            }
            Blank()
            Text(this.busy ? '保存中…' : '保存')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onPrimary)
              .backgroundColor(this.selectedText.length === 0 || this.busy
                ? this.colors.surfaceContainerHigh : this.colors.primary)
              .opacity(this.selectedText.length === 0 || this.busy ? 0.5 : 1)
              .height(MD3_TOUCH_TARGET_MIN)
              .padding({ left: 24, right: 24 })
              .borderRadius(HMOS_RADIUS_BUTTON)
              .onClick(() => {
                if (this.selectedText.length === 0 || this.busy) {
                  return;
                }
                this.onSave();
              })
              .hoverEffect(HoverEffect.Highlight)
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 14, bottom: 16 })
        }
        .width('100%')
        .height(SHEET_HEIGHT)
        .backgroundColor(this.colors.surface)
        .borderRadius({
          topLeft: MD3_RADIUS_EXTRA_LARGE,
          topRight: MD3_RADIUS_EXTRA_LARGE,
          bottomLeft: 0,
          bottomRight: 0,
        })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
    }
  }
}
