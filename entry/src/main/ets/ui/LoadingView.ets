/**
 * 迁移自 legado: app/src/main/java/io/legado/app/ui/widget/components/EmptyMessage.kt
 *              + app/src/main/java/io/legado/app/ui/widget/EmptyMessageView.kt（老 View 版颜文字空态）
 *              + app/src/main/java/io/legado/app/ui/widget/components/LoadMoreFooter.kt（加载/错误两态）
 *
 * 差异：
 *   · Compose 侧是 AnimatedContent(targetState = isLoading) 的二态切换 + 独立的错误/空态组件；
 *     鸿蒙侧把「加载中 / 空 / 错误重试」收敛成一个三态组件，用 LoadingState 显式表达，
 *     避免页面里散落 if (loading) ... else if (error) ... 的三段式；
 *   · EmptyMessage 的颜文字彩蛋逐字保留（7 个 face），点一下换一个（对应 onFaceClick 的交互），
 *     并把 faces 开放成参数，页面可传自己的文案；
 *   · EmptyMessage 的 isLoading 分支 → LoadingState.LOADING（LoadingProgress + 文案）；
 *   · LoadMoreFooter 的「错误 + 重试」→ LoadingState.ERROR（文案 + 重试按钮，detail 可滚动展示原因）；
 *   · 颜色全部取 theme token（primary / onSurface / onSurfaceVariant / error / outlineVariant），
 *     无硬编码色值；触控尺寸取 MD3_TOUCH_TARGET_MIN。
 *
 * 用法：
 *   LoadingView({ state: this.state, onRetry: () => { this.reload() } })            // 三态
 *   LoadingView({ state: LoadingState.EMPTY, message: '书架还是空的' })              // 只当空态用
 *   LoadingView({ state: LoadingState.ERROR, detail: err.message, onRetry: ... })   // 只当错误页用
 */
import { TYPO_BODY_L, TYPO_BODY } from '../theme/Typography';
import {
  Md3ColorScheme,
  ThemeTokens,
  MD3_TOUCH_TARGET_MIN,
} from '../theme/ThemeTokens';
import { HIcon } from './HarmonyIcon';
import { HMOS_RADIUS_FULL } from '../theme/HmosTokens';

/** 三态枚举 */
export enum LoadingState {
  /** 加载中：进度圈 + 文案 */
  LOADING = 0,
  /** 空状态：颜文字 + 文案 +（可选）引导按钮 */
  EMPTY = 1,
  /** 错误：颜文字 + 错误文案 +（可选）详情 + 重试按钮 */
  ERROR = 2,
}

/** 各态默认文案（迁移自 legado 的 R.string.loading / empty / error） */
const DEFAULT_LOADING_TEXT: string = '正在加载…';
const DEFAULT_EMPTY_TEXT: string = '这里什么都没有';
const DEFAULT_ERROR_TEXT: string = '加载失败';
/** 默认颜文字（逐字取自 EmptyMessageView.kt / EmptyMessage.kt 的 faces） */
const DEFAULT_FACES: string[] = ['(；′⌒`)', '(つ﹏⊂)', '(•̀ᴗ•́)و', '(๑•́ ₃ •̀๑)', '(눈‸눈)', '(ಥ﹏ಥ)', '(｡•́︿•̀｡)'];
/** 加载中态用的颜文字（空态/错误态之外的第三张脸） */
const ERROR_FACE: string = '(；´д｀)ゞ';
/** 间距（vp） */
const LOADING_CONTENT_GAP: number = 16;
const LOADING_PADDING: number = 16;
/** 尺寸（vp） */
const LOADING_INDICATOR_SIZE: number = 36;
const LOADING_MIN_HEIGHT: number = 160;
const LOADING_BUTTON_MIN_WIDTH: number = 96;
/** 字号（fp） */
const LOADING_FACE_FONT_SIZE: number = 32;
const LOADING_TEXT_FONT_SIZE: number = TYPO_BODY_L;
const LOADING_DETAIL_FONT_SIZE: number = TYPO_BODY;
const LOADING_BUTTON_FONT_SIZE: number = TYPO_BODY_L;
/** 按钮圆角（vp）：胶囊 */
const LOADING_BUTTON_RADIUS: number = MD3_TOUCH_TARGET_MIN / 2;
/** 文案最大宽度（vp）：过长的提示按两行折行，不撑满全屏 */
const LOADING_TEXT_MAX_WIDTH: number = 280;
/** 详情文案最大行数 */
const LOADING_DETAIL_MAX_LINES: number = 3;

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
 * 加载中 / 空状态 / 错误重试 三态组件。
 *
 * 只负责「画」和「把点击回传」，不发请求：state 由页面持有，onRetry / onAction 里页面去改 state。
 */
@Component
export struct LoadingView {
  /** 当前状态（页面持有） */
  @Prop state: LoadingState = LoadingState.LOADING;
  /** 主文案；空串时按 state 取默认中文文案 */
  @Prop message: string = '';
  /** 错误详情（仅 ERROR 态显示，最多 3 行，超出省略） */
  @Prop detail: string = '';
  /** 空态的颜文字池（点一下随机换一个），空数组则不显示颜文字 */
  faces: string[] = DEFAULT_FACES;
  /** 空态引导按钮文案，空串则不显示 */
  @Prop actionText: string = '';
  /** 重试按钮文案（仅 ERROR 态） */
  @Prop retryText: string = '重试';
  /** ERROR 态是否显示重试按钮 */
  @Prop showRetry: boolean = true;
  /** 紧凑模式：用于列表底部等窄空间（去掉颜文字、减小最小高度） */
  @Prop compact: boolean = false;
  /** 当前色板（由页面按主题解析后传入，省略则走 defaultColors()） */
  /** @Prop：主题切换时色板是「换整个对象」，普通字段只在创建时赋值一次，不会跟着变（深色下会糊成一片） */
  @Prop colors: Md3ColorScheme = defaultColors();
  /** 重试回调 */
  onRetry: () => void = () => {
  };
  /** 空态引导按钮回调 */
  onAction: () => void = () => {
  };

  /** 当前颜文字下标（点一下换下一个，取模循环） */
  @State private faceIndex: number = 0;

  /* ─────────── 以下为逻辑方法（都不叫 build） ─────────── */

  /** 按状态取主文案 */
  private resolveMessage(): string {
    if (this.message.length > 0) {
      return this.message;
    }
    if (this.state === LoadingState.EMPTY) {
      return DEFAULT_EMPTY_TEXT;
    }
    if (this.state === LoadingState.ERROR) {
      return DEFAULT_ERROR_TEXT;
    }
    return DEFAULT_LOADING_TEXT;
  }

  /** 当前颜文字：错误态固定一张脸，空态从池里轮换 */
  private resolveFace(): string {
    if (this.state === LoadingState.ERROR) {
      return ERROR_FACE;
    }
    if (this.faces.length === 0) {
      return '';
    }
    const index: number = this.faceIndex % this.faces.length;
    return this.faces[index];
  }

  /** 是否显示颜文字 */
  private showFace(): boolean {
    if (this.compact || this.state === LoadingState.LOADING) {
      return false;
    }
    return this.resolveFace().length > 0;
  }

  /** 是否显示底部按钮 */
  private showButton(): boolean {
    if (this.state === LoadingState.ERROR) {
      return this.showRetry;
    }
    if (this.state === LoadingState.EMPTY) {
      return this.actionText.length > 0;
    }
    return false;
  }

  /** 当前按钮文案 */
  private buttonText(): string {
    return this.state === LoadingState.ERROR ? this.retryText : this.actionText;
  }

  /** 换一张颜文字 */
  private changeFace(): void {
    if (this.faces.length === 0) {
      return;
    }
    this.faceIndex = (this.faceIndex + 1) % this.faces.length;
  }

  /** 点按钮：错误态走 onRetry，空态走 onAction */
  private handleButtonClick(): void {
    if (this.state === LoadingState.ERROR) {
      this.onRetry();
      return;
    }
    this.onAction();
  }

  /** 主文案颜色：错误态用 error 色强调 */
  private messageColor(): number {
    return this.state === LoadingState.ERROR ? this.colors.error : this.colors.onSurfaceVariant;
  }

  /** 最小高度：紧凑模式减半 */
  private minHeight(): number {
    return this.compact ? LOADING_MIN_HEIGHT / 2 : LOADING_MIN_HEIGHT;
  }

  /* ─────────── 以下为 UI 片段 ─────────── */

  @Builder
  faceView() {
    // HarmonyOS 7 空状态：矢量图标 + 12% 主题色圆底，替换上游的颜文字。
    // 颜文字在不同字体/字号下粗细不一，真机上就是截图里那个「随手拼的哭脸」。
    Stack() {
      HIcon({
        name: this.state === LoadingState.ERROR ? 'info' : 'bookshelf',
        iconSize: this.compact ? 32 : 52,
        color: this.colors.primary
      })
    }
    .width(this.compact ? 56 : 88)
    .height(this.compact ? 56 : 88)
    .borderRadius(HMOS_RADIUS_FULL)
    .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
    .onClick(() => {
      this.changeFace();
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  @Builder
  actionButton() {
    Text(this.buttonText())
      .fontSize(LOADING_BUTTON_FONT_SIZE)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.colors.onPrimary)
      .textAlign(TextAlign.Center)
      .constraintSize({ minWidth: LOADING_BUTTON_MIN_WIDTH })
      .height(MD3_TOUCH_TARGET_MIN)
      .padding({ left: 20, right: 20 })
      .borderRadius(LOADING_BUTTON_RADIUS)
      .backgroundColor(this.colors.primary)
      .onClick(() => {
        this.handleButtonClick();
      })
      .hoverEffect(HoverEffect.Highlight)
  }

  build() {
    Column() {
      if (this.state === LoadingState.LOADING) {
        LoadingProgress()
          .width(LOADING_INDICATOR_SIZE)
          .height(LOADING_INDICATOR_SIZE)
          .color(this.colors.primary)
      } else if (this.showFace()) {
        this.faceView()
      } else {
        // 空态但禁用了颜文字：用一个细描边圆点占位，避免文案贴顶
        Column()
          .width(LOADING_INDICATOR_SIZE)
          .height(LOADING_INDICATOR_SIZE)
          .borderRadius(LOADING_INDICATOR_SIZE / 2)
          .border({ width: 1, color: this.colors.outlineVariant })
      }

      Text(this.resolveMessage())
        .fontSize(LOADING_TEXT_FONT_SIZE)
        .fontColor(this.messageColor())
        .textAlign(TextAlign.Center)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: LOADING_TEXT_MAX_WIDTH })
        .margin({ top: LOADING_CONTENT_GAP })

      if (this.state === LoadingState.ERROR && this.detail.length > 0) {
        Text(this.detail)
          .fontSize(LOADING_DETAIL_FONT_SIZE)
          .fontColor(this.colors.onSurfaceVariant)
          .textAlign(TextAlign.Center)
          .maxLines(LOADING_DETAIL_MAX_LINES)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: LOADING_TEXT_MAX_WIDTH })
          .margin({ top: LOADING_CONTENT_GAP / 2 })
      }

      if (this.showButton()) {
        this.actionButton()
      }
    }
    .width('100%')
    .constraintSize({ minHeight: this.minHeight() })
    .padding(LOADING_PADDING)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }
}
