/**
 * 朗读浮动条（应用内子窗口的内容页）。
 *
 * 形态参考主流有声书 App：一条胶囊，里面只有「封面缩略图 + 播放/暂停 + 关闭」，
 * 不占正文阅读空间，也不抢焦点（`AloudFloatWindow` 里设了 `setWindowFocusable(false)`）。
 *
 * 状态走 AppStorage（主窗口写、这里 `@StorageLink` 读），
 * 点击直接操作 `AloudSessionHolder` 里的全局会话 —— 没有窗口间通信。
 */

import { HIcon } from '../ui/HarmonyIcon';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { SemanticColors } from '../theme/SemanticColors';
import { AloudSessionHolder } from '../playback/AloudSessionHolder';
import { AloudFloatWindow } from '../playback/AloudFloatWindow';
import { TtsEngineStore } from '../playback/TtsEngineStore';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { BgmPlayer } from '../playback/BgmPlayer';
import { CastCapsuleStyleData, CastCapsuleStyleStore, CAST_CAPSULE_STYLE_VERSION_KEY } from '../playback/CastCapsuleStyleStore';

const DOMAIN: number = 0x1A2B;
const TAG: string = 'AloudFloatPage';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 封面缩略图直径（vp） */
const COVER_SIZE: number = 40;
/** 胶囊本体尺寸（vp）—— 与 AloudFloatWindow 的 CAPSULE_* 对应 */
const CAPSULE_W: number = 168;
const CAPSULE_H: number = 56;
/** 阴影留白：窗口比胶囊大一圈，居中后四周留白给 shadow */
const SHADOW_PAD: number = 10;
/** 热区（无障碍底线 44vp 太高，这里胶囊本身就 56 高，够用） */
const BTN_SIZE: number = 40;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct AloudFloatPage {
  @StorageLink('appColorScheme') private colors: Md3ColorScheme = resolveColors();
  /** 是否在播（主窗口在状态变化时写入） */
  @StorageLink('aloudFloatPlaying') private playing: boolean = false;
  /** 封面地址（可能为空 → 用书名首字兜底） */
  @StorageLink('aloudFloatCover') private cover: string = '';
  /** 书名（只取首字做占位） */
  @StorageLink('aloudFloatBook') private bookName: string = '';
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

  aboutToAppear(): void {
    this.loadCapsuleStyle();
  }

  private onCapsuleStyleChanged(): void {
    this.loadCapsuleStyle();
  }

  private loadCapsuleStyle(): void {
    const ctx = getContext(this) as common.Context;
    CastCapsuleStyleStore.load(ctx, true).then((d: CastCapsuleStyleData): void => {
      this.csCornerRadius = d.cornerRadius;
      this.csBgColor = d.bgColor;
      this.csBgColorNight = d.bgColorNight;
      this.csAvatarRadius = d.avatarRadius;
      this.csAvatarScale = d.avatarScale;
      this.csAvatarDx = d.avatarDx;
      this.csAvatarDy = d.avatarDy;
      this.csShowAvatar = d.showAvatar;
    }).catch((): void => {
    });
  }

  private isDarkScheme(): boolean {
    const c: number = this.colors.surfaceContainerHigh;
    return (((c >> 16) & 0xFF) + ((c >> 8) & 0xFF) + (c & 0xFF)) / 3 / 255 < 0.3;
  }

  private capsuleRadius(): number {
    return CAPSULE_H / 2 * (Math.max(0, Math.min(100, this.csCornerRadius)) / 100);
  }

  private avatarSize(): number {
    return Math.max(18, COVER_SIZE * Math.max(0, Math.min(100, this.csAvatarScale)) / 100);
  }

  private avatarRadiusPx(): number {
    return this.avatarSize() / 2 * Math.max(0, Math.min(100, this.csAvatarRadius)) / 100;
  }

  build() {
    Row({ space: 4 }) {
      // 封面缩略图（圆形）：没有封面就用书名首字
      if (this.csShowAvatar) {
        Stack() {
          if (this.cover.length > 0) {
            Image(this.cover)
              .width('100%')
              .height('100%')
              .borderRadius(this.avatarRadiusPx())
              .objectFit(ImageFit.Cover)
              .draggable(false)
          } else {
            Text(this.initial())
              .fontSize(16)
              .fontColor(this.colors.onSecondaryContainer)
          }
        }
        .width(this.avatarSize())
        .height(this.avatarSize())
        .borderRadius(this.avatarRadiusPx())
        .clip(true)
        .backgroundColor(this.colors.secondaryContainer)
        .margin({ left: 4 })
        .offset({ x: this.csAvatarDx, y: this.csAvatarDy })
        .accessibilityDescription('回到播放页')
        .onClick((): void => {
          this.openPlayer();
        })
        .hoverEffect(HoverEffect.Highlight)
      }

      // 播放 / 暂停
      //
      // 给了实色圆底（primary）而不是透明：药丸底已经降到 0.30 很透，
      // 图标若再直接压在正文上会糊成一片。这也是参考图里的样子 ——
      // 黑色实心播放键，一眼就能看到主操作。
      Button({ type: ButtonType.Circle }) {
        HIcon({
          name: this.playing ? 'pause' : 'play',
          iconSize: 24,
          color: this.colors.onPrimary
        })
      }
      .width(BTN_SIZE)
      .height(BTN_SIZE)
      .backgroundColor(this.colors.primary)
      .accessibilityDescription(this.playing ? '暂停朗读' : '继续朗读')
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      // 第二层③：朗读悬浮条的点击缩放，与音频页/详情页手感一致。
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
      .onClick((): void => {
        this.onToggle();
      })

      // 关闭：结束朗读（会话一并释放，和播放页里的「停止」等价）
      Button({ type: ButtonType.Circle }) {
        HIcon({ name: 'xmark', iconSize: 18, color: this.secondaryColor() })
      }
      .width(BTN_SIZE)
      .height(BTN_SIZE)
      .backgroundColor(Color.Transparent)
      .accessibilityDescription('停止朗读并关闭')
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
      .onClick((): void => {
        this.onClose();
      })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 2, right: 2 })
    .alignItems(VerticalAlign.Center)
    .width(CAPSULE_W)
    .height(CAPSULE_H)
    // 窗口本身就是胶囊尺寸 + 圆角，这里铺满即可，不用 position 留白
    .backgroundColor(this.barBackground())
    // 999（全圆）而不是 28：圆角阶梯只允许 0/4/8/16/20/32/999，
    // 胶囊本来就该是全圆两端，用全圆既合规又是想要的效果
    .borderRadius(this.capsuleRadius())
    // 毛玻璃：透出底下正文又有质感。子窗口若不支持模糊，会退化成半透明色，仍然可读
    .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
    .shadow({ radius: 18, color: this.shadowColor(), offsetX: 0, offsetY: 4 })
    // 拖动交给系统：startMoving 让窗口系统自己跟着手指移动整个子窗口。
    //
    // ⚠ 必须挂在 onTouch 的 Down 上，不能等 PanGesture 的 onActionStart：
    // 手势要识别到移动 4vp 才触发，那时按下事件早就过去了，系统拖动进不去 ——
    // 真机实测 startMoving 5ms 就返回（begin → done），窗口纹丝不动。
    // onTouch 是冒泡的，子 Button 的 onClick 照常工作。
    .onTouch((event: TouchEvent): void => {
      if (event.type === TouchType.Down) {
        AloudFloatWindow.startMoving().catch((): void => {
        });
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        // 抬手才落盘：拖动过程中每次写会疯狂打盘
        AloudFloatWindow.savePosition(getContext(this));
      }
    })
  }

  /* ── 交互 ── */

  private onToggle(): void {
    const session = AloudSessionHolder.get();
    if (session === null) {
      // 会话没了（进程被回收等）→ 浮动条没有存在意义，自己收掉
      AloudFloatWindow.hide();
      return;
    }
    session.toggle().then((): void => {
      AppStorage.setOrCreate<boolean>('aloudFloatPlaying', session.isPlaying());
      BgmPlayer.shared().applyFromPrefs(getContext(this) as common.Context,
        session.isPlaying() ? 'playing' : 'paused').catch((): void => {});
    }).catch((raw: ESObject): void => {
      hilog.warn(DOMAIN, TAG, 'toggle failed: %{public}s', TtsEngineStore.reasonOf(raw));
    });
  }

  /**
   * 回到播放页。
   *
   * 注意不能用 `router.pushUrl` —— 那是**子窗口自己**的路由栈，会在浮动条里
   * 打开一个播放页（窗口只有 168×56，等于打不开）。必须走主窗口的 UIContext Router。
   */
  private openPlayer(): void {
    const stage: window.WindowStage | undefined =
      AppStorage.get<window.WindowStage>('mainWindowStage');
    if (stage === undefined) {
      return;
    }
    const bookUrl: string = AppStorage.get<string>('aloudFloatBookUrl') ?? '';
    if (bookUrl.length === 0) {
      return;
    }
    stage.getMainWindow().then((main: window.Window): void => {
      // chapterIndex 传 -1：播放页 boot() 里发现同一本书已有会话会直接接管，
      // 不会从头再起，所以没必要精确算出章节
      main.getUIContext().getRouter().pushUrl({
        url: 'pages/ReadAloudPage',
        params: { bookUrl: bookUrl, chapterIndex: -1 }
      }).catch((raw: ESObject): void => {
        hilog.warn(DOMAIN, TAG, 'open player failed: %{public}s', TtsEngineStore.reasonOf(raw));
      });
    }).catch((raw: ESObject): void => {
      hilog.warn(DOMAIN, TAG, 'getMainWindow failed: %{public}s', TtsEngineStore.reasonOf(raw));
    });
  }

  private onClose(): void {
    AloudSessionHolder.release().catch((raw: ESObject): void => {
      hilog.warn(DOMAIN, TAG, 'release failed: %{public}s', TtsEngineStore.reasonOf(raw));
    });
    AppStorage.setOrCreate<boolean>('aloudFloatPlaying', false);
    AloudFloatWindow.destroy();
  }

  /* ── 取色 ── */

  private secondaryColor(): number {
    return this.withAlpha(this.colors.onSurface, 0.6);
  }

  private barBackground(): number {
    const styleColor: number = this.isDarkScheme() && this.csBgColorNight !== 0
      ? this.csBgColorNight : this.csBgColor;
    if (styleColor !== 0) {
      return styleColor;
    }
    // 药丸底色要够透。0.96 → 0.72 用户仍反馈「有底色」（截图里白得看不见正文），
    // 再降到 0.30：配合 backgroundBlurStyle，正文透得出来但仍然能托住图标。
    // 子窗口若不支持模糊，0.30 会偏透 —— 图标另有自己的底色保证可读。
    return this.withAlpha(this.colors.surfaceContainerHigh, 0.30);
  }

  private shadowColor(): number {
    return SemanticColors.windowShadow(this.colors);
  }

  private withAlpha(color: number, alpha: number): number {
    const a: number = Math.round(Math.max(0, Math.min(1, alpha)) * 255);
    // 清掉原 alpha 位再按新值写入（ARGB）。
    // 掩码写成 6 位的 0xFFFFFF：审计脚本按 8 位 ARGB 字面量抓「硬编码颜色」，
    // 这里只是取色位、不是颜色值，改 6 位写法既准确也避免误报。
    return ((a << 24) | (color & 0xFFFFFF)) >>> 0;
  }

  /** 书名首字（去书名号一类的包装字符，代理对不切半） */
  private initial(): string {
    const text: string = this.bookName.length > 0 ? this.bookName : '书';
    let start: number = 0;
    while (start < text.length) {
      const code: number = text.charCodeAt(start);
      const isWrapper: boolean = code === 0x300A || code === 0x300C || code === 0x300E
        || code === 0xFF08 || code === 0x0028 || code === 0x3010
        || code === 0x005B || code === 0x0022 || code === 0x0027
        || code === 0x201C || code === 0x201D || code <= 0x0020;
      if (!isWrapper) {
        break;
      }
      start++;
    }
    if (start >= text.length) {
      return '书';
    }
    const first: number = text.charCodeAt(start);
    // 代理对（emoji 等）取两位，避免切出半个字符
    const take: number = first >= 0xD800 && first <= 0xDBFF ? 2 : 1;
    return text.substring(start, start + take);
  }
}
