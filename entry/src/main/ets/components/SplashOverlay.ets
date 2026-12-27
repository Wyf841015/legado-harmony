/**
 * 启动闪屏 —— 参照 tvbox-harmony/components/SplashOverlay.ets。
 *
 * 为什么不用 manifest 的 startWindowIcon 直接显示选中图标：
 *   startWindowIcon 是静态资源，运行时 setAlternateIcon 切换桌面图标不会改变它，
 *   所以冷启动会先闪一下默认图标。这里按 tvbox 的做法把 startWindowIcon 设为
 *   全透明图，由应用内 SplashOverlay 读取 AppStorage('appIconId') 显示用户选中的
 *   图标，并与圆环一起放大淡入，再进入主界面。
 *
 * 配色全部走本工程 MD3 token（不照搬 tvbox 的硬编码色值），适配深浅主题与自定义配色；
 * 圆环/图标/文字共用同一时间源逐帧驱动，图标放大到 1 时圆环正好画满。
 */
import { DEFAULT_APP_ICON_ID, getAppIconById } from '../utils/AppIconManager';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { SemanticColors } from '../theme/SemanticColors';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
// RING_SIZE=224 / strokeWidth=10 → 内圆半径 = 112 - 10 = 102
// ICON_SIZE=164 / 圆角34 → 圆角矩形最远点 ≈ 102，四角正好抵到内圆、不压盖
const RING_SIZE: number = 224;
const ICON_SIZE: number = 164;
const ICON_RADIUS: number = 34;
/** 圆环绘制与图标/文字放大共用同一时长 */
const DRAW_DURATION: number = 1400;

@Component
export struct SplashOverlay {
  /** 用户选中的图标 ID（由 MainTabsPage 的 @StorageLink 传入，@Prop 不支持构造初始化 @StorageLink） */
  @Prop iconId: string = DEFAULT_APP_ICON_ID;
  @StorageLink(APP_COLOR_SCHEME_KEY) colors: Md3ColorScheme = ThemeTokens.current();
  @State private ringProgress: number = 0;
  @State private iconOpacity: number = 0;
  @State private iconScale: number = 0.55;
  @State private splashOpacity: number = 1;
  private animStart: number = 0;
  onDone: () => void = (): void => {};

  private easeInOut(t: number): number {
    return t < 0.5 ? 2 * t * t : 1 - Math.pow(-2 * t + 2, 2) / 2;
  }

  private stepAnim(): void {
    const t: number = Math.min((Date.now() - this.animStart) / DRAW_DURATION, 1);
    const eased: number = this.easeInOut(t);
    this.ringProgress = eased * 100;
    this.iconOpacity = eased;
    this.iconScale = 0.55 + eased * 0.45;
    if (t < 1) {
      setTimeout((): void => { this.stepAnim(); }, 16);
    }
  }

  aboutToAppear(): void {
    // 120ms 后开始画环；圆环进度、图标缩放与文字缩放同一时间源，严格同步
    setTimeout((): void => {
      this.animStart = Date.now();
      this.stepAnim();
    }, 120);
    // 闪屏整体淡出：2.3s 开始、0.4s 淡完、2.7s 回调
    setTimeout((): void => {
      animateTo({ duration: 400, curve: Curve.EaseIn }, (): void => {
        this.splashOpacity = 0;
      });
    }, 2300);
    setTimeout((): void => { this.onDone(); }, 2700);
  }

  build() {
    Column() {
      Stack() {
        Progress({ value: this.ringProgress, total: 100, type: ProgressType.Ring })
          .width(RING_SIZE)
          .height(RING_SIZE)
          .color(this.colors.primary)
          .backgroundColor(SemanticColors.transparent())
          .style({ strokeWidth: 10 })

        Stack() {
          Image(getAppIconById(this.iconId).res)
            .width(ICON_SIZE)
            .height(ICON_SIZE)
            .borderRadius(ICON_RADIUS)
            .objectFit(ImageFit.Cover)
        }
        .width(ICON_SIZE)
        .height(ICON_SIZE)
        .borderRadius(ICON_RADIUS)
        .border({ width: 1, color: Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08) })
        .opacity(this.iconOpacity)
        .scale({ x: this.iconScale, y: this.iconScale })
        .shadow({ radius: 28, color: SemanticColors.shadow(this.colors), offsetX: 0, offsetY: 14 })
      }
      .width(RING_SIZE)
      .height(RING_SIZE)

      Text('阅读')
        .fontSize(30)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.primary)
        .margin({ top: 26 })
        .opacity(this.iconOpacity)
        .scale({ x: this.iconScale, y: this.iconScale })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    // 与系统 startWindowBackground 同源，且铺满状态栏/挖孔区，避免上下露出接缝
    .backgroundColor(this.colors.background)
    .expandSafeArea([SafeAreaType.SYSTEM, SafeAreaType.CUTOUT],
      [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .opacity(this.splashOpacity)
  }
}
