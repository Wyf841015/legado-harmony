/**
 * 朗读浮动胶囊（弹簧收缩式）。
 *
 * ## 两种形态
 *
 * - **收起**：只剩封面圆圈（52×52）。全程不挡正文，是"在播"的最小提示。
 * - **展开**：封面 + 播放暂停 / 上一章 / 下一章 / 快退 / 快进 + 关闭。
 *
 * 点封面切换两种形态，过渡用 `curves.springMotion` —— 照 lxmusic-harmony
 * 的做法（`BottomBar.applyLayoutAnimated`）：`animateTo` 包住状态切换，
 * 宽度、透明度、子组件的进出都按同一条弹簧曲线插值，所以是"弹出来"而不是
 * "跳出来"。
 *
 * ## 为什么封面是唯一的开关
 *
 * 胶囊要能拖动，整条挂 `PanGesture`。若整条都能点，拖动结束会被判成点击
 * （两者都是手指按下再抬起）。只把 onClick 挂在封面这一块，按钮各有自己的
 * onClick 会吃掉点击，拖动则交给外层手势 —— 三个交互互不干扰。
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
 * ## 状态
 *
 * 全部从 `AloudSessionHolder` 现读，不做本地副本 —— 会话是唯一事实来源。
 * 全局浮层用 `wrapBuilder` 构造，Builder 不能传参，所以书名/封面走
 * AppStorage（播放时由会话侧写入）。
 */

import { AloudSessionHolder } from '../playback/AloudSessionHolder';
import { ReadAloudSession } from '../playback/ReadAloudWiring';
import { curves } from '@kit.ArkUI';
import { HIcon } from './HarmonyIcon';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { SemanticColors } from '../theme/SemanticColors';
import { GlassScene, ImmersiveMaterialConfig } from '../theme/ImmersiveMaterialConfig';
import { MaterialPrefs } from '../theme/MaterialPrefs';
import { blurStyleFor, glassOn } from '../theme/MaterialBlur';
import { CastCapsuleStyleData, CastCapsuleStyleStore, CAST_CAPSULE_STYLE_VERSION_KEY } from '../playback/CastCapsuleStyleStore';
import { BP_WIDTH } from '../theme/BreakpointObserver';
import { common } from '@kit.AbilityKit';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 展开态标记：全局浮层宿主据此把展开条水平居中（收起态仍贴右下角） */
const KEY_EXPANDED: string = 'aloudFloatExpanded';
/** 全局浮层拿不到页面态，书名/封面只能走 AppStorage（播放时由会话侧写入） */
const KEY_BOOK: string = 'aloudFloatBook';
const KEY_COVER: string = 'aloudFloatCover';
const KEY_BOOK_URL: string = 'aloudFloatBookUrl';

/**
 * 胶囊高度——与底部导航栏 HdsTabs 的 barHeight(HDS_BAR_H=56) 对齐，
 * 视觉上「浮动播控」和「底部导航」是同一套悬浮胶囊语言。
 * 收起态宽度 COLLAPSED_W 也正好是 56，成正圆。
 */
const CAPSULE_H: number = 56;
const COVER_SIZE: number = 40;
/** 比封面小一档：操作键是封面的附属，和封面等大会抢视觉 */
const BTN_SIZE: number = 32;
/** 关闭键再小一档，且无实色底 —— 它是"退出"，不该和播控键抢注意力 */
const CLOSE_SIZE: number = 24;
const GAP: number = 6;
const PAD: number = 8;
/** 收起态 = 封面直径 + 两侧留白 */
const COLLAPSED_W: number = COVER_SIZE + PAD * 2;
/** 展开态 = 留白 + 封面 + 6 段间距 + 5 个播控键 + 关闭键 + 留白 */
const EXPANDED_W: number = PAD + COVER_SIZE + GAP * 6 + BTN_SIZE * 5 + CLOSE_SIZE + PAD;
/** 快进/快退的秒数（与系统卡片按秒的语义保持一致） */
const SKIP_SECONDS: number = 15;
/** 弹簧动画时长（毫秒） */
const ANIM_MS: number = 320;
/** 与会话对齐播放状态的间隔（毫秒） */
const SYNC_INTERVAL_MS: number = 1500;
/**
 * 封面自转的步进间隔与步长。
 *
 * 50ms × 3° = 60°/秒，6 秒一圈 —— 唱片那种慢速匀速感。
 * 不用 animateTo(iterations:-1) 做无限动画：那个一旦启动没法中途停，
 * 而这里必须能随播放/暂停随时停住。定时器 + 累加角度是可控的，
 * 20fps 对一张圆形缩略图足够顺滑。
 */
const ROTATE_TICK_MS: number = 50;
const ROTATE_STEP_DEG: number = 3;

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
  /** 是否展开（弹簧切换到这一层状态）；走 AppStorage 让浮层宿主同步居中 */
  @StorageLink(KEY_EXPANDED) private expanded: boolean = false;
  /** 窗口宽度（vp）：展开态限制最大宽度，避免超出屏幕 */
  @StorageProp(BP_WIDTH) private winWidth: number = 360;
  /** 收起态封面缩略图的缩放，给展开时一点"呼吸"感 */
  @State private coverScale: number = 1.0;
  /** 封面旋转角度（播放中持续自转，像唱片） */
  @State private coverAngle: number = 0;
  /** 封面（页面内承载时宿主可传真实值；全局浮层留空则回落到 AppStorage） */
  @Prop coverUrl: string = '';
  @StorageLink(KEY_BOOK) private bookName: string = '';
  @StorageLink(KEY_COVER) private storedCover: string = '';
  /** 点封面 → 回播放页（全局承载时走内建实现：Builder 传不进外部回调） */
  onOpenPlayer: () => void = (): void => {
    this.openPlayerBuiltin();
  };

  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  @StorageLink(CAST_CAPSULE_STYLE_VERSION_KEY) @Watch('onCapsuleStyleChanged')
  private capsuleStyleVer: number = 0;
  @State private csCornerRadius: number = 100;
  @State private csBgColor: number = 0;
  @State private csBgColorNight: number = 0;
  @State private csAvatarRadius: number = 100;
  @State private csAvatarScale: number = 100;
  @State private csAvatarDx: number = 0;
  @State private csAvatarDy: number = 0;
  @State private csShowAvatar: boolean = true;
  @State private csShowName: boolean = true;
  @State private csShowPool: boolean = true;

  /** 拖动位移（vp）——相对初始停靠点 */
  @State private dragDx: number = 0;
  @State private dragDy: number = 0;
  /** 手势开始时的位移基准 */
  private baseDx: number = 0;
  private baseDy: number = 0;
  /** 手势过程中是否真的移动过 —— 移动过就不算点击，避免拖完误触展开 */
  private moved: boolean = false;
  /** 状态同步定时器句柄（-1 = 未启动） */
  private syncTimer: number = -1;
  /** 封面旋转定时器句柄（-1 = 未转） */
  private rotateTimer: number = -1;

  private withAlpha(color: number, alpha: number): number {
    const a: number = Math.round(Math.max(0, Math.min(1, alpha)) * 255);
    return ((a << 24) | (color & 0xFFFFFF)) >>> 0;
  }

  /**
   * 底色亮度 < 0.3 视为深色主题。
   * Md3ColorScheme 不带 isDark 标志（只有 ReaderTheme 有），按实际底色自算是唯一可靠口径。
   */
  private isDarkScheme(): boolean {
    const c: number = this.colors.surfaceContainerHigh;
    const r: number = (c >> 16) & 0xFF;
    const g: number = (c >> 8) & 0xFF;
    const b: number = c & 0xFF;
    return (r + g + b) / 3 / 255 < 0.3;
  }

  private barBackground(): number {
    if (this.capsuleBgOverride() !== 0) {
      return this.capsuleBgOverride();
    }
    // 玻璃底色**取场景配置里的 tint，不要自己算主题色透明度**。
    //
    // 依据（对标 lxmusic-harmony / 派音的悬浮控件配方）：
    //   悬浮条要的是「底子极淡 + 背后内容透出来」，派音那颗圆钮就 10% 白底、
    //   1vp 亮边、**不画阴影** —— 原话是「加阴影、加高光边、把底调厚，
    //   反而会变成一块实心白牌子」。
    //   本组件之前用 surfaceContainerHigh 的 0.88 / 0.72，那是「卡片/弹层」那一档的
    //   厚度，压在一条悬浮条上必然是一块实心白牌（真机两轮反馈「没有半透明、没有玻璃态」）。
    //
    // TTS_PLAYER_BAR 场景本来就配好了 tint：浅色 0x33FFFFFF（20% 白）、
    // 深色 0x5912110F。这里直接取它，与主题页材质档位设置自动联动。
    // 玻璃不可用（用户关掉 / 设备不支持 / 低算力被策略关）时补实色 ——
    // 否则只剩一层「半透明脏底」，比纯色更难看（MaterialBlur 的调用约定）。
    if (!glassOn(GlassScene.TTS_PLAYER_BAR, MaterialPrefs.current())) {
      return this.withAlpha(this.colors.surfaceContainerHigh, 1.0);
    }
    return ImmersiveMaterialConfig.tintFor(GlassScene.TTS_PLAYER_BAR,
      this.isDarkScheme(), MaterialPrefs.current());
  }

  /** 玻璃亮边：浅色纯白、深色 40% 白（派音 c_glass_edge 同一口径） */
  private barEdgeColor(): number {
    return SemanticColors.glassEdge(this.isDarkScheme());
  }

  private loadCapsuleStyle(force: boolean = false): void {
    const ctx = getContext(this) as common.Context;
    CastCapsuleStyleStore.load(ctx, force).then((d: CastCapsuleStyleData): void => {
      this.csCornerRadius = d.cornerRadius;
      this.csBgColor = d.bgColor;
      this.csBgColorNight = d.bgColorNight;
      this.csAvatarRadius = d.avatarRadius;
      this.csAvatarScale = d.avatarScale;
      this.csAvatarDx = d.avatarDx;
      this.csAvatarDy = d.avatarDy;
      this.csShowAvatar = d.showAvatar;
      this.csShowName = d.showName;
      this.csShowPool = d.showPool;
    }).catch((): void => {
    });
  }

  private onCapsuleStyleChanged(): void {
    this.loadCapsuleStyle(true);
  }

  private capsuleBgOverride(): number {
    const styleColor: number = this.isDarkScheme() && this.csBgColorNight !== 0
      ? this.csBgColorNight : this.csBgColor;
    return styleColor;
  }

  private capsuleRadius(): number {
    const ratio: number = Math.max(0, Math.min(100, this.csCornerRadius)) / 100;
    return CAPSULE_H / 2 * ratio;
  }

  private avatarSize(): number {
    const ratio: number = Math.max(0, Math.min(100, this.csAvatarScale)) / 100;
    return Math.max(18, COVER_SIZE * ratio);
  }

  private avatarRadiusPx(): number {
    const ratio: number = Math.max(0, Math.min(100, this.csAvatarRadius)) / 100;
    return this.avatarSize() / 2 * ratio;
  }

  /**
   * 收起态是只有封面的圆形悬浮按钮，必须保持封面与白底同心；
   * 样式里的头像偏移只在展开成胶囊条（有文字/按钮的空间）时生效，
   * 且按胶囊高度留白钳制，避免大偏移把封面推出圆角边界。
   */
  private avatarOffsetX(): number {
    if (!this.expanded) {
      return 0;
    }
    const room: number = Math.max(0, (this.barWidth() - this.avatarSize()) / 2 - PAD);
    return Math.max(-room, Math.min(room, this.csAvatarDx));
  }

  private avatarOffsetY(): number {
    if (!this.expanded) {
      return 0;
    }
    const room: number = Math.max(0, (CAPSULE_H - this.avatarSize()) / 2);
    return Math.max(-room, Math.min(room, this.csAvatarDy));
  }

  /** 空音色不再显示「默认音色」占位，展开条也更紧凑 */
  private voiceLabel(): string {
    const session: ReadAloudSession | null = this.session();
    const voice: string = session !== null ? session.currentVoice() : '';
    return voice === '默认音色' ? '' : voice;
  }

  private bookLabel(): string {
    return this.bookName.length > 0 ? this.bookName : '朗读';
  }

  /** 中文按 1 字 1 字号、其他字符按 0.55 字号估算标题宽，用于精确计算展开条宽度 */
  private labelWidth(text: string, fontSize: number, maxWidth: number): number {
    let units: number = 0;
    for (let i: number = 0; i < text.length; i++) {
      units += text.charCodeAt(i) > 255 ? 1 : 0.55;
    }
    return Math.min(maxWidth, Math.max(fontSize * 2, Math.ceil(units * fontSize)));
  }

  private barWidth(): number {
    if (!this.expanded) {
      return COLLAPSED_W;
    }
    const firstW: number = this.csShowAvatar ? this.avatarSize() : 28;
    const name: string = this.csShowName ? this.bookLabel() : '';
    const pool: string = this.csShowPool ? this.voiceLabel() : '';
    let children: number = 7; // 首项 + 5 个播控键 + 关闭
    let w: number = PAD * 2 + firstW + BTN_SIZE * 5 + CLOSE_SIZE;
    if (name.length > 0) {
      children += 1;
      w += this.labelWidth(name, 12, 80);
    }
    if (pool.length > 0) {
      children += 1;
      w += this.labelWidth(pool, 11, 60);
    }
    // 子项间距：children 个子项之间有 children-1 个 GAP
    w += GAP * (children - 1);
    const maxW: number = Math.max(COLLAPSED_W, Math.min(360, this.winWidth - 32));
    return Math.min(maxW, w);
  }

  aboutToAppear(): void {
    // 新浮层实例默认收起；避免上次展开态残留在 AppStorage 里
    if (this.expanded) {
      this.expanded = false;
    }
    this.loadCapsuleStyle(false);
    this.syncPlaying();
    // 每 1.5 秒跟会话对一次状态。
    //
    // 只靠点击后回正是不够的：朗读自己在后台播完一章自动进下一章、用户从
    // 播放页或系统卡片按了暂停，这些都不经过这个组件，图标会一直停在旧状态。
    this.syncTimer = setInterval((): void => {
      this.syncPlaying();
    }, SYNC_INTERVAL_MS);
  }

  aboutToDisappear(): void {
    if (this.syncTimer >= 0) {
      clearInterval(this.syncTimer);
      this.syncTimer = -1;
    }
    this.stopRotation();
    this.expanded = false;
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

  private effectiveCover(): string {
    return this.coverUrl.length > 0 ? this.coverUrl : this.storedCover;
  }

  private syncPlaying(): void {
    const session: ReadAloudSession | null = AloudSessionHolder.get();
    this.playing = session !== null && session.isPlaying();
    // 转不转跟着播放态走 —— 这个方法是所有状态变化的汇聚点
    this.applyRotation();
  }

  /**
   * 展开 / 收起，弹簧过渡。
   *
   * `animateTo` 的闭包里只改状态，宽度、子组件的进出由框架按同一条曲线插值。
   * 参数照 lxmusic-harmony 的 `springMotion(0.5, 0.7, 0.6)`：响应 0.5s、
   * 阻尼 0.7（约一次轻微回弹）、重叠 0.6。
   */
  private toggleExpanded(): void {
    this.getUIContext().animateTo({
      duration: ANIM_MS,
      curve: curves.springMotion(0.5, 0.7, 0.6)
    }, (): void => {
      this.expanded = !this.expanded;
      // 展开时封面略放大，收起时还原 —— 两段反向缩放让弹簧更有"弹出"的手感
      this.coverScale = this.expanded ? 1.06 : 1.0;
    });
  }

  /** 开始自转（已在转就不重复起） */
  private startRotation(): void {
    if (this.rotateTimer >= 0) {
      return;
    }
    this.rotateTimer = setInterval((): void => {
      this.coverAngle = (this.coverAngle + ROTATE_STEP_DEG) % 360;
    }, ROTATE_TICK_MS);
  }

  /** 停住。不复位角度 —— 停在哪就从哪继续，突然归零会"跳"一下 */
  private stopRotation(): void {
    if (this.rotateTimer >= 0) {
      clearInterval(this.rotateTimer);
      this.rotateTimer = -1;
    }
  }

  /** 按当前播放态决定转或不转（状态同步后调一次即可） */
  private applyRotation(): void {
    if (this.playing) {
      this.startRotation();
    } else {
      this.stopRotation();
    }
  }

  private session(): ReadAloudSession | null {
    return AloudSessionHolder.get();
  }

  /**
   * 播放 / 暂停。
   *
   * **先翻图标再等应答**：`toggle()` 要等 TTS 引擎真正起停（几百毫秒），
   * 期间按钮还显示旧图标，用户会以为没点上而反复戳。这里乐观更新，
   * 失败或状态被引擎改写时再以会话为准回正。
   */
  private onToggle(): void {
    const session: ReadAloudSession | null = this.session();
    if (session === null) {
      return;
    }
    this.playing = !this.playing;
    session.toggle().then((): void => {
      this.syncPlaying();
    }).catch((): void => {
      this.syncPlaying();
    });
  }

  private onChapter(delta: number): void {
    const session: ReadAloudSession | null = this.session();
    if (session === null) {
      return;
    }
    session.switchChapter(delta).catch((): void => {
    });
  }

  /**
   * 快进 / 快退。
   *
   * 粒度是**段**，不是秒 —— 朗读的天然单位就是句段。秒数经
   * `segmentsForSeconds` 折算（内含 ×4 放大，15 秒约 20 段），否则一次只
   * 挪三四句，听感上等于没动。
   */
  private onSkip(forward: boolean): void {
    const session: ReadAloudSession | null = this.session();
    if (session === null) {
      return;
    }
    const steps: number = session.segmentsForSeconds(SKIP_SECONDS);
    const target: number = session.currentIndex() + (forward ? steps : -steps);
    if (target >= session.segmentCount()) {
      this.onChapter(1);
      return;
    }
    if (target < 0) {
      this.onChapter(-1);
      return;
    }
    session.seekToSegment(target).catch((): void => {
    });
  }

  private onStop(): void {
    AloudSessionHolder.release().catch((): void => {
    });
  }

  /** 播控键统一外观：圆形、弱底、无边框 */
  @Builder
  private controlButton(icon: string, desc: string, action: () => void, primary: boolean) {
    Button({ type: ButtonType.Circle }) {
      HIcon({
        name: icon,
        iconSize: 18,
        color: primary ? this.colors.onPrimary : this.colors.onSurfaceVariant
      })
    }
    .width(BTN_SIZE)
    .height(BTN_SIZE)
    .backgroundColor(primary ? this.colors.primary
      : this.withAlpha(this.colors.surfaceContainerHighest, 0.6))
    .accessibilityDescription(desc)
    .stateStyles({ pressed: { opacity: 0.55 }, disabled: { opacity: 0.4 } })
    .onClick((): void => {
      action();
    })
  }

  build() {
    Row({ space: GAP }) {
      // ── 封面：唯一的形态开关（角色胶囊样式可关头像，但保留可点播控入口） ──
      if (this.csShowAvatar) {
        Stack() {
          if (this.effectiveCover().length > 0) {
            Image(this.effectiveCover())
              .width('100%')
              .height('100%')
              .borderRadius(this.avatarRadiusPx())
              .objectFit(ImageFit.Cover)
              .draggable(false)
          } else {
            Text(this.bookName.length > 0 ? this.bookName.substring(0, 1) : '书')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSecondaryContainer)
          }
        }
        .width(this.avatarSize())
        .height(this.avatarSize())
        .borderRadius(this.avatarRadiusPx())
        .backgroundColor(this.colors.secondaryContainer)
        .clip(true)
        .scale({ x: this.coverScale, y: this.coverScale })
        .rotate({ angle: this.coverAngle })
        .margin({ left: this.expanded ? PAD : 0 })
        .offset({ x: this.avatarOffsetX(), y: this.avatarOffsetY() })
        .accessibilityDescription(this.expanded ? '收起播放控制' : '展开播放控制')
      // 单击展开/收起，双击回播放页。
      //
      // 必须用 GestureGroup(Exclusive) 而不是 onClick + TapGesture：两者并存时
      // 双击会连带触发单击，于是"双击回播放页"的过程里胶囊先弹开一下再跳页。
      // Exclusive 下双击成立就吃掉单击。
      //
      // 代价：单击要等双击判定超时（约 300ms）才生效，展开手感会稍钝。这是
      // 双击语义的固有成本，用户明确要双击就接受它。
      .gesture(
        GestureGroup(GestureMode.Exclusive,
          TapGesture({ count: 2 })
            .onAction((): void => {
              if (this.moved) {
                return;
              }
              this.onOpenPlayer();
            }),
          TapGesture({ count: 1 })
            .onAction((): void => {
              // 拖动过就不当点击（否则拖完松手会顺手展开）
              if (this.moved) {
                return;
              }
              this.toggleExpanded();
            })
        )
      )
      } else {
        Button({ type: ButtonType.Circle }) {
          HIcon({
            name: this.playing ? 'pause' : 'play',
            iconSize: 16,
            color: this.colors.onPrimary
          })
        }
        .width(28)
        .height(28)
        .backgroundColor(this.colors.primary)
        .margin({ left: this.expanded ? PAD : 0 })
        .accessibilityDescription(this.expanded ? '收起播放控制' : '展开播放控制')
        .onClick((): void => {
          this.toggleExpanded();
        })
      }

      if (this.expanded && this.csShowName) {
        Text(this.bookLabel())
          .fontSize(12)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      if (this.expanded && this.csShowPool && this.voiceLabel().length > 0) {
        Text(this.voiceLabel())
          .fontSize(11)
          .fontColor(this.withAlpha(this.colors.onSurface, 0.65))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 60 })
      }

      // ── 展开态：5 个播控键 + 一个弱化关闭 ──
      if (this.expanded) {
        // ⚠ 播放键必须**内联**写，不能走 @Builder。
        //
        // @Builder 的参数是**按值**传的：`this.playing ? 'pause' : 'play'`
        // 在 Builder 调用那一刻就固定下来了，之后 `playing` 再变也不会重建
        // 那一块 —— 表现就是点了播放/暂停图标不动，得等展开收缩（整块重建）
        // 才更新。只有这个键的图标依赖状态，其余四个都是常量，可以继续走
        // Builder。
        Button({ type: ButtonType.Circle }) {
          HIcon({
            name: this.playing ? 'pause' : 'play',
            iconSize: 18,
            color: this.colors.onPrimary
          })
        }
        .width(BTN_SIZE)
        .height(BTN_SIZE)
        .backgroundColor(this.colors.primary)
        .accessibilityDescription(this.playing ? '暂停朗读' : '继续朗读')
        .stateStyles({ pressed: { opacity: 0.55 }, disabled: { opacity: 0.4 } })
        .onClick((): void => {
          this.onToggle();
        })

        this.controlButton('skip_previous', '上一章', (): void => {
          this.onChapter(-1);
        }, false)
        this.controlButton('skip_next', '下一章', (): void => {
          this.onChapter(1);
        }, false)
        this.controlButton('chevron_left', '快退一段', (): void => {
          this.onSkip(false);
        }, false)
        this.controlButton('chevron_right', '快进一段', (): void => {
          this.onSkip(true);
        }, false)

        // 关闭：无底色、更小，跟在最后。隐藏语义的「退出」不该和最常用的
        // 播控键一样重。
        Button({ type: ButtonType.Circle }) {
          HIcon({ name: 'xmark', iconSize: 14, color: this.colors.onSurfaceVariant })
        }
        .width(CLOSE_SIZE)
        .height(CLOSE_SIZE)
        .backgroundColor(Color.Transparent)
        .margin({ right: PAD })
        .accessibilityDescription('停止朗读并关闭')
        .stateStyles({ pressed: { opacity: 0.55 }, disabled: { opacity: 0.4 } })
        .onClick((): void => {
          this.onStop();
        })
      }
    }
    // 宽度是弹簧的主角：收起 56 → 展开 276，中间由框架插值到整数帧
    // 收起态只有封面：主轴居中 + 不再靠固定左 margin 定位，
    // 这样头像尺寸按「胶囊样式」缩小时封面仍在圆形正中间（border 占位也不会偏）。
    .justifyContent(this.expanded ? FlexAlign.Start : FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .width(this.barWidth())
    .height(CAPSULE_H)
    .borderRadius(this.capsuleRadius())
    .backgroundColor(this.barBackground())
    // 走项目统一的材质映射（与 ui/BottomNav 同一套）：
    //   - 档位由主题页「界面材质 → 强度」决定，用户关掉材质时 blurStyleFor 返回 NONE
    //   - 必须带 colorMode：不跟随应用主题时，系统浅色 + 应用深色会糊出浅底、正文压不住
    // 位置在自绘浮层里，systemMaterial 是 out of scope 的，只有 backgroundBlurStyle 生效。
    .backgroundBlurStyle(blurStyleFor(GlassScene.TTS_PLAYER_BAR, MaterialPrefs.current()), {
      colorMode: this.isDarkScheme() ? ThemeColorMode.DARK : ThemeColorMode.LIGHT,
      scale: 1.0
    })
    // 亮边：玻璃「有厚度」靠的就是这条亮边 —— 浅色纯白、深色 40% 白。
    // 原先 10% 的 onSurface 灰边在浅色正文上等于没画。
    .border({ width: 1, color: this.barEdgeColor() })
    // 派音悬浮控件不画阴影（加了就成了「浮起来的一块白牌」）。这里只留极轻一层，
    // 保证在浅色正文上仍有浮起层次，但不足以压成实色。
    .shadow({ radius: 8, color: SemanticColors.floatShadow(this.colors), offsetX: 0, offsetY: 2 })
    // 页面内拖动：父容器不动，offsetX/offsetY 是稳定的累计位移
    .offset({ x: this.dragDx, y: this.dragDy })
    .gesture(
      PanGesture({ fingers: 1, distance: 6 })
        .onActionStart((): void => {
          this.baseDx = this.dragDx;
          this.baseDy = this.dragDy;
          this.moved = false;
        })
        .onActionUpdate((event: GestureEvent): void => {
          this.dragDx = this.baseDx + event.offsetX;
          this.dragDy = this.baseDy + event.offsetY;
          if (Math.abs(event.offsetX) > 4 || Math.abs(event.offsetY) > 4) {
            this.moved = true;
          }
        })
        .onActionEnd((): void => {
          // 松手后短暂保留标记，等 onClick 读完再复位
          setTimeout((): void => {
            this.moved = false;
          }, 120);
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
@Component
struct AloudFloatOverlayHost {
  @StorageLink(KEY_EXPANDED) private expanded: boolean = false;

  build() {
    // OverlayManager 默认把节点居中放；外层全屏 Stack 把节点压到底部。
    // 收起态贴右下角；展开态这条变宽的控制条改为水平居中，避免右侧超出屏幕。
    Stack({ alignContent: Alignment.Bottom }) {
      Row() {
        AloudFloatBar()
      }
      .width('100%')
      .justifyContent(this.expanded ? FlexAlign.Center : FlexAlign.End)
      .padding({ left: 16, right: 16, bottom: 120 })
      .hitTestBehavior(HitTestMode.Transparent)
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(HitTestMode.Transparent)
  }
}

@Builder
export function aloudFloatOverlayBuilder(): void {
  // ⚠ OverlayManager 默认把节点**居中**放在页面上（官方文档明确写了），
  // 直接给胶囊加 margin 是没用的 —— 它会飘在正文正中间挡字。
  // 所以外面包一层全屏 Stack，把胶囊推到底部；展开时由宿主居中。
  //
  // 这层必须 hitTestBehavior(Transparent)：否则它铺满屏幕后会吃掉所有点击，
  // 页面上的按钮、翻页手势全都会失效。
  AloudFloatOverlayHost()
}
