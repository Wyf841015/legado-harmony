/**
 * 朗读浮动胶囊。
 *
 * ## 两种承载方式
 *
 * 1. **页面内浮层**（阅读页）：作为普通子组件放在页面 Stack 里
 * 2. **全局浮层**（其余所有页面）：`OverlayManager.addComponentContent` 挂
 *    `ComponentContent` —— 在整个应用的所有页面上都可见，同时仍是 UI 树内
 *    组件，拖动跟手
 *
 * 全局浮层用 `wrapBuilder` 构造，Builder 函数不能传页面态，所以这个组件
 * **不依赖宿主**：书名/封面从 AppStorage 取，播放状态从会话现读。
 *
 * ## 为什么不继续用子窗口
 *
 * ## 为什么放弃子窗口
 *
 * 之前用 `windowStage.createSubWindow` 做跨页面浮层，在这台真机上
 * `createSubWindow` / `showWindow` 一路返回 `1300002`（窗口未找到），
 * 调换过调用顺序、加过透明背景、加过失败兜底，四次都没能让它显示出来。
 * 页面内浮层走的是普通 ArkUI 组件树，没有窗口模块参与，确定性完全不同。
 *
 * 代价：浮层只属于它所在的那一个页面。所以用在**阅读页** ——
 * 用户听书时绝大多数时间都在阅读页看正文。
 *
 * ## 拖动
 *
 * 页面内拖动可以直接用 `event.offsetX/offsetY`：组件所在的父容器不动，
 * offset 是相对手势起点的稳定累计位移。（子窗口那套不行，因为移动的是
 * 窗口本身，坐标系跟着跑，会形成反馈回路。）
 *
 * ## 状态
 *
 * 全部从 `AloudSessionHolder` 现读，不做本地副本 —— 会话是唯一事实来源。
 * 播放状态变了靠父页面传入的 `playing` 刷新。
 */

import { AloudSessionHolder } from '../playback/AloudSessionHolder';
import { ReadAloudSession } from '../playback/ReadAloudWiring';
import { HIcon } from './HarmonyIcon';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 全局浮层拿不到页面态，书名/封面只能走 AppStorage（播放时由会话侧写入） */
const KEY_BOOK: string = 'aloudFloatBook';
const KEY_COVER: string = 'aloudFloatCover';
const KEY_BOOK_URL: string = 'aloudFloatBookUrl';

/** 胶囊本体尺寸（vp） */
const CAPSULE_W: number = 132;
const CAPSULE_H: number = 52;
const COVER_SIZE: number = 40;
/** 比封面小一档：操作键是封面的附属，和封面等大会抢视觉 */
const BTN_SIZE: number = 32;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Component
export struct AloudFloatBar {
  /**
   * 播放态由组件自己维护，不从父页面传。
   *
   * 朗读在后台跑，状态变化不经过页面刷新；靠 @Prop 单向下发的话，用户点过
   * 暂停之后父页面不知道，图标会一直停在"暂停"上。这里自己读会话、
   * 点击后自己翻转。
   */
  @State private playing: boolean = true;
  /** 封面（页面内承载时宿主可传真实值；全局浮层留空则回落到 AppStorage） */
  @Prop coverUrl: string = '';
  @StorageLink(KEY_BOOK) private bookName: string = '';
  @StorageLink(KEY_COVER) private storedCover: string = '';
  /** 点封面 → 回播放页（全局承载时走内建实现：Builder 传不进外部回调） */
  onOpenPlayer: () => void = (): void => {
    this.openPlayerBuiltin();
  };
  /** 点关闭 → 结束朗读 */
  onClose: () => void = (): void => {
    this.closeBuiltin();
  };

  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  /** 拖动位移（vp）——相对初始停靠点 */
  @State private dragDx: number = 0;
  @State private dragDy: number = 0;
  /** 手势开始时的位移基准 */
  private baseDx: number = 0;
  private baseDy: number = 0;

  private withAlpha(color: number, alpha: number): number {
    const a: number = Math.round(Math.max(0, Math.min(1, alpha)) * 255);
    return ((a << 24) | (color & 0xFFFFFF)) >>> 0;
  }

  private barBackground(): number {
    // 半透明药丸：太实会挡住正文（用户反馈过「有底色」），太透图标又糊
    return this.withAlpha(this.colors.surfaceContainerHigh, 0.72);
  }

  aboutToAppear(): void {
    this.syncPlaying();
  }

  /** 回到播放页（全局浮层没有宿主页面，只能自己起跳） */
  private openPlayerBuiltin(): void {
    const url: string = AppStorage.get<string>(KEY_BOOK_URL) ?? '';
    if (url.length === 0) {
      return;
    }
    this.getUIContext().getRouter().pushUrl({
      url: 'pages/ReadAloudPage',
      params: { bookUrl: url }
    }).catch((): void => {
    });
  }

  /** 结束朗读。全局浮层自己不会被销毁，由 Overlay 侧的轮询发现无会话后移除 */
  private closeBuiltin(): void {
    AloudSessionHolder.release().catch((): void => {
    });
  }

  private effectiveCover(): string {
    return this.coverUrl.length > 0 ? this.coverUrl : this.storedCover;
  }

  private syncPlaying(): void {
    const session: ReadAloudSession | null = AloudSessionHolder.get();
    this.playing = session !== null && session.isPlaying();
  }

  private onToggle(): void {
    const session: ReadAloudSession | null = AloudSessionHolder.get();
    if (session === null) {
      return;
    }
    session.toggle().then((): void => {
      this.syncPlaying();
    }).catch((): void => {
      this.syncPlaying();
    });
  }

  build() {
    Row({ space: 6 }) {
      // 封面缩略图：点击回播放页
      Stack() {
        if (this.effectiveCover().length > 0) {
          Image(this.effectiveCover())
            .width(COVER_SIZE)
            .height(COVER_SIZE)
            .borderRadius(COVER_SIZE / 2)
            .objectFit(ImageFit.Cover)
            .draggable(false)
        } else {
          Text(this.bookName.length > 0 ? this.bookName.substring(0, 1) : '书')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.colors.onSecondaryContainer)
        }
      }
      .width(COVER_SIZE)
      .height(COVER_SIZE)
      .borderRadius(COVER_SIZE / 2)
      .backgroundColor(this.colors.secondaryContainer)
      .clip(true)
      .margin({ left: 8 })
      .accessibilityDescription('回到播放页')
      .onClick((): void => {
        this.onOpenPlayer();
      })

      // 不要 Blank()：它把按钮顶到最右，封面与按钮之间空出一大片，看着散。
      // 按钮紧跟封面，间距交给 Row 的 space。

      // 播放 / 暂停：实色圆底，压在正文上也醒目
      Button({ type: ButtonType.Circle }) {
        HIcon({
          name: this.playing ? 'pause' : 'play',
          iconSize: 19,
          color: this.colors.onPrimary
        })
      }
      .width(BTN_SIZE)
      .height(BTN_SIZE)
      .backgroundColor(this.colors.primary)
      .accessibilityDescription(this.playing ? '暂停朗读' : '继续朗读')
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => {
        this.onToggle();
      })

      // 关闭：与播放键**同一套圆形语言** —— 同尺寸、同形状，只是配色弱一档。
      // 之前用无底色 X 配实色播放键，两者形态不在一个体系里，看着不像一组。
      Button({ type: ButtonType.Circle }) {
        HIcon({ name: 'xmark', iconSize: 17, color: this.colors.onSurfaceVariant })
      }
      .width(BTN_SIZE)
      .height(BTN_SIZE)
      .backgroundColor(this.withAlpha(this.colors.surfaceContainerHighest, 0.75))
      .margin({ right: 8 })
      .accessibilityDescription('停止朗读并关闭')
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => {
        this.onClose();
      })
    }
    .width(CAPSULE_W)
    .height(CAPSULE_H)
    .borderRadius(CAPSULE_H / 2)
    .backgroundColor(this.barBackground())
    .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
    .shadow({ radius: 16, color: this.withAlpha(0x000000, 0.2), offsetX: 0, offsetY: 4 })
    // 页面内拖动：父容器不动，offsetX/offsetY 是稳定的累计位移
    .offset({ x: this.dragDx, y: this.dragDy })
    .gesture(
      PanGesture({ fingers: 1, distance: 6 })
        .onActionStart((): void => {
          this.baseDx = this.dragDx;
          this.baseDy = this.dragDy;
        })
        .onActionUpdate((event: GestureEvent): void => {
          this.dragDx = this.baseDx + event.offsetX;
          this.dragDy = this.baseDy + event.offsetY;
        })
    )
  }
}

/**
 * 全局浮层的 Builder。
 *
 * 必须是顶层 `@Builder`：`wrapBuilder` / `ComponentContent` 不收成员方法，
 * 也没法传参 —— 这正是这个胶囊坚持自包含的原因。
 */
@Builder
export function aloudFloatOverlayBuilder(): void {
  // ⚠ OverlayManager 默认把节点**居中**放在页面上（官方文档明确写了），
  // 直接给胶囊加 margin 是没用的 —— 它会飘在正文正中间挡字。
  // 所以外面包一层全屏 Stack，把胶囊推到右下角。
  //
  // 这层必须 hitTestBehavior(Transparent)：否则它铺满屏幕后会吃掉所有点击，
  // 页面上的按钮、翻页手势全都会失效。
  Stack({ alignContent: Alignment.BottomEnd }) {
    AloudFloatBar()
      .margin({ right: 16, bottom: 120 })
  }
  .width('100%')
  .height('100%')
  .hitTestBehavior(HitTestMode.Transparent)
}
