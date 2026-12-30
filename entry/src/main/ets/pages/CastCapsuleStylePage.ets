/**
 * 角色胶囊样式（语音设置 → 胶囊样式 / 上游 MainRouteCastCapsuleStyle）。
 *
 * 迁移来源（GPL-3.0，legado 上游 HapeLee/legado-with-MD3）：
 *   ui/book/readaloud/cast/CastCapsuleStyleScreen.kt
 *   domain 侧：feature/reader/core/cast/CastCapsuleStyle.kt
 *   store 侧：help/readaloud/cast/CastCapsuleStyleStore.kt
 *
 * 胶囊是什么：朗读时正文上方悬浮的那条「头像 + 角色名 + 音色池」小药丸，
 * 用来告诉用户「现在是谁在念」。本页调它的外观。
 *
 * 字段与上游一一对应（13 个）：
 *   cornerRadius(0-100, 100=全圆) / bgColor / bgColorNight / bgImage / bgImageNight
 *   avatarRadius / avatarScale / avatarDx / avatarDy
 *   showAvatar / showName / showPool
 *
 * 存储：全部落在 preferences，前缀 `cast.capsule.`；布尔存 `.b` 的 0/1
 * （与 settings/SettingsListShell 的既有约定一致，避免类型混用）。
 *
 * 本页带实时预览：改任何参数，上方那条胶囊立刻变。上游同样是「所见即所得」，
 * 因为调圆角/偏移这类数值，光看数字没法判断效果。
 *
 * 已接入：朗读悬浮胶囊 AloudFloatBar（颜色/圆角/头像几何/显示项）与 AloudFloatPage；
 *   bgImage / bgImageNight 暂未提供图片选择器（保留字段兼容上游数据）。
 */
import { HIconButton, TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { HIcon } from '../ui/HarmonyIcon';
import { router } from '@kit.ArkUI';
import common from '@ohos.app.ability.common';
import { ToastHelper } from '../ui/ToastHelper';
import { AppPrefs } from '../utils/AppPrefs';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_TAG, HMOS_RADIUS_SMALL,
  HMOS_FONT_PRIMARY_DARK
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { PresetPalettes } from '../theme/PresetPalettes';
import { CastCapsuleStyleStore } from '../playback/CastCapsuleStyleStore';
import { AppButton, APP_BTN_LG, APP_BTN_TEXT } from '../ui/AppButton';
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** preferences 前缀：与上游 CastCapsuleStyleStore 的 key 空间对齐 */
const P: string = 'cast.capsule.';

/** 常用底色（0 = 跟随主题） */
class ColorOption {
  label: string = '';
  value: number = 0;

  constructor(label: string, value: number) {
    this.label = label;
    this.value = value;
  }
}

/** 常用底色（0 = 跟随主题）：色板定义在 theme/PresetPalettes，页面只做映射 */
function buildBgColorOptions(): ColorOption[] {
  const out: ColorOption[] = [];
  const presets = PresetPalettes.capsuleBgPresets();
  for (let i = 0; i < presets.length; i++) {
    out.push(new ColorOption(presets[i].label, presets[i].value));
  }
  return out;
}

const BG_COLORS: ColorOption[] = buildBgColorOptions();

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 0xARGb → #AARRGGBB 字符串（ArkUI 接受 '#AARRGGBB' 形式的十六进制色） */
function hexColor(argb: number): string {
  const s: string = argb.toString(16).padStart(8, '0');
  return `#${s}`;
}

@Entry
@Component
struct CastCapsuleStylePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  /* 13 个字段（默认值与上游 CastCapsuleStyle 的默认值一致） */
  @State private cornerRadius: number = 100;
  @State private bgColor: number = 0;
  @State private bgColorNight: number = 0;
  @State private bgImage: string = '';
  @State private bgImageNight: string = '';
  @State private avatarRadius: number = 100;
  @State private avatarScale: number = 100;
  @State private avatarDx: number = 0;
  @State private avatarDy: number = 0;
  @State private showAvatar: boolean = true;
  @State private showName: boolean = true;
  @State private showPool: boolean = true;

  @State private isLoaded: boolean = false;

  private ctx: common.Context | null = null;

  /** 首次显示紧跟 aboutToAppear，跳过一次，避免开页查两遍库 */
  private firstShowHandled: boolean = false;

  /**
   * 从子页返回时刷新。本页是 @Entry 页面，这个钩子由框架调用;
   * 缺了它就是「在子页改完数据，返回看到的还是旧列表」。
   * 这里调用的方法与 aboutToAppear 里是同一个，行为一致。
   */
  onPageShow(): void {
    if (!this.firstShowHandled) {
      this.firstShowHandled = true;
      return;
    }
    this.loadAll();
  }

  aboutToAppear(): void {
    this.ctx = getContext(this) as common.Context;
    this.loadAll().catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  private async loadAll(): Promise<void> {
    if (this.ctx === null) {
      return;
    }
    const ctx: common.Context = this.ctx;
    this.cornerRadius = await AppPrefs.getNumber(ctx, `${P}cornerRadius`, 100);
    this.bgColor = await AppPrefs.getNumber(ctx, `${P}bgColor`, 0);
    this.bgColorNight = await AppPrefs.getNumber(ctx, `${P}bgColorNight`, 0);
    this.bgImage = await AppPrefs.getString(ctx, `${P}bgImage`, '');
    this.bgImageNight = await AppPrefs.getString(ctx, `${P}bgImageNight`, '');
    this.avatarRadius = await AppPrefs.getNumber(ctx, `${P}avatarRadius`, 100);
    this.avatarScale = await AppPrefs.getNumber(ctx, `${P}avatarScale`, 100);
    this.avatarDx = await AppPrefs.getNumber(ctx, `${P}avatarDx`, 0);
    this.avatarDy = await AppPrefs.getNumber(ctx, `${P}avatarDy`, 0);
    this.showAvatar = (await AppPrefs.getNumber(ctx, `${P}showAvatar.b`, 1)) !== 0;
    this.showName = (await AppPrefs.getNumber(ctx, `${P}showName.b`, 1)) !== 0;
    this.showPool = (await AppPrefs.getNumber(ctx, `${P}showPool.b`, 1)) !== 0;
    this.isLoaded = true;
  }

  private saveNumber(key: string, value: number): void {
    if (this.ctx === null) {
      return;
    }
    AppPrefs.setNumber(this.ctx, `${P}${key}`, value).then((): void => {
      CastCapsuleStyleStore.bump();
    }).catch((e: Error) => {
      ToastHelper.short(`保存失败：${e.message}`);
    });
  }

  private saveBool(key: string, value: boolean): void {
    if (this.ctx === null) {
      return;
    }
    AppPrefs.setNumber(this.ctx, `${P}${key}.b`, value ? 1 : 0).then((): void => {
      CastCapsuleStyleStore.bump();
    }).catch((e: Error) => {
      ToastHelper.short(`保存失败：${e.message}`);
    });
  }

  private resetAll(): void {
    this.cornerRadius = 100;
    this.bgColor = 0;
    this.bgColorNight = 0;
    this.bgImage = '';
    this.bgImageNight = '';
    this.avatarRadius = 100;
    this.avatarScale = 100;
    this.avatarDx = 0;
    this.avatarDy = 0;
    this.showAvatar = true;
    this.showName = true;
    this.showPool = true;
    if (this.ctx === null) {
      return;
    }
    const ctx: common.Context = this.ctx;
    Promise.all([
      AppPrefs.setNumber(ctx, `${P}cornerRadius`, 100),
      AppPrefs.setNumber(ctx, `${P}bgColor`, 0),
      AppPrefs.setNumber(ctx, `${P}bgColorNight`, 0),
      AppPrefs.setString(ctx, `${P}bgImage`, ''),
      AppPrefs.setString(ctx, `${P}bgImageNight`, ''),
      AppPrefs.setNumber(ctx, `${P}avatarRadius`, 100),
      AppPrefs.setNumber(ctx, `${P}avatarScale`, 100),
      AppPrefs.setNumber(ctx, `${P}avatarDx`, 0),
      AppPrefs.setNumber(ctx, `${P}avatarDy`, 0),
      AppPrefs.setNumber(ctx, `${P}showAvatar.b`, 1),
      AppPrefs.setNumber(ctx, `${P}showName.b`, 1),
      AppPrefs.setNumber(ctx, `${P}showPool.b`, 1)
    ]).then((): void => {
      CastCapsuleStyleStore.bump();
      ToastHelper.short('已恢复默认');
    }).catch((e: Error) => {
      ToastHelper.short(`恢复失败：${e.message}`);
    });
  }

  /* ── 预览计算 ── */

  private previewBg(): number | string {
    if (this.bgColor !== 0) {
      return hexColor(this.bgColor);
    }
    // 跟随主题：用正文反色派生的那层淡底（这里用 surfaceContainerHigh 近似）
    return this.colors.surfaceContainerHigh;
  }

  /** 胶囊高度固定 40，圆角按比例换算（100 = 全圆 = 高/2） */
  private previewRadius(): number {
    const h: number = 40;
    return h / 2 * (Math.max(0, Math.min(100, this.cornerRadius)) / 100);
  }

  /** 头像直径 = 基线 28 × avatarScale% */
  private avatarSize(): number {
    return 28 * (Math.max(0, Math.min(100, this.avatarScale)) / 100);
  }

  private avatarRadiusPx(): number {
    const d: number = this.avatarSize();
    return d / 2 * (Math.max(0, Math.min(100, this.avatarRadius)) / 100);
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  // HarmonyOS 7 标准页面转场：新页淡入并轻微上移，返回时加速淡出
  pageTransition() {
    PageTransitionEnter({ type: RouteType.None, duration: 300, curve: Curve.FastOutSlowIn })
      .opacity(0)
      .translate({ y: 16 })
    PageTransitionExit({ type: RouteType.None, duration: 200, curve: Curve.FastOutSlowIn })
      .opacity(0)
      .translate({ y: -8 })
  }

  build() {
    Navigation() {
      Column() {

        Scroll() {
          Column() {
            this.previewCard()
            this.geometryCard()
            this.avatarCard()
            this.visibilityCard()
            this.noteCard()
            Blank().height(HMOS_GAP_SECTION)
          }
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title('胶囊样式', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }

  /**
   * 标题栏右侧内容（原自绘顶栏的右侧操作）。
   *
   * 自绘顶栏拿不到系统返回手势与标题动效，且 `.systemMaterial()` 挂在普通 Row 上
   * 不生效（`Material inactive: out of scope`）；改由 Navigation 标题栏承载。
   */
  @Builder
  navMenus() {
    Row({ space: 4 }) {
      HIconButton({
        name: 'refresh',
        iconColor: this.colors.onSurface,
        description: '恢复默认',
        onTap: (): void => {
          this.resetAll();
        }
      })
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  /* ─────────── 实时预览 ─────────── */

  @Builder
  previewCard() {
    Column() {
      Text('预览')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .width('100%')
        .margin({ bottom: 10 })

      // 模拟正文背景
      Column() {
        Row() {
          // 头像
          if (this.showAvatar) {
            Stack() {
              HIcon({ name: 'face_smiling', iconSize: this.avatarSize() * 0.6, color: this.colors.onPrimary })
            }
            .width(this.avatarSize())
            .height(this.avatarSize())
            .borderRadius(this.avatarRadiusPx())
            .backgroundColor(this.colors.primary)
            .margin({
              left: 8 + this.avatarDx,
              top: this.avatarDy
            })
          }
          // 角色名
          if (this.showName) {
            Text('旁白')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.bgColor !== 0 && this.bgColor < PresetPalettes.CAPSULE_LIGHT_THRESHOLD
                ? HMOS_FONT_PRIMARY_DARK : this.colors.onSurface)
              .margin({ left: this.showAvatar ? 6 : 10 })
          }
          // 音色池
          if (this.showPool) {
            Text('默认音色')
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(this.bgColor !== 0 && this.bgColor < PresetPalettes.CAPSULE_LIGHT_THRESHOLD
                ? Md3ColorScheme.withAlpha(HMOS_FONT_PRIMARY_DARK, 0.8) : this.colors.onSurfaceVariant)
              .margin({ left: 6 })
          }
          Blank()
        }
        .height(40)
        .width('100%')
        .borderRadius(this.previewRadius())
        .backgroundColor(this.previewBg())
        .alignItems(VerticalAlign.Center)
        .padding({ right: 12 })
      }
      .width('100%')
      .padding(12)
      .borderRadius(HMOS_RADIUS_BUTTON)
      .backgroundColor(this.colors.surfaceContainer)

      Text(`圆角 ${this.cornerRadius} · 头像 ${this.avatarScale}% · 偏移 (${this.avatarDx}, ${this.avatarDy})`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 8 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 几何（圆角 + 底色） ─────────── */

  @Builder
  geometryCard() {
    Column() {
      Text('底板')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .width('100%')
        .margin({ bottom: 8 })

      this.sliderRow('圆角', `${this.cornerRadius}`, this.cornerRadius, 0, 100, (v: number): void => {
        this.cornerRadius = Math.round(v);
        this.saveNumber('cornerRadius', this.cornerRadius);
      })
      Text('100 = 正好是高度的一半（全圆）；0 = 直角')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 10 })

      Text('底色')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 6 })
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(BG_COLORS, (c: ColorOption) => {
          Row() {
            if (c.value !== 0) {
              Column()
                .width(12)
                .height(12)
                .borderRadius(HMOS_RADIUS_SMALL)
                .backgroundColor(hexColor(c.value))
                .border({ width: 1, color: Md3ColorScheme.withAlpha(this.colors.onSurface, 0.2) })
                .margin({ right: 4 })
            }
            Text(c.label)
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.bgColor === c.value ? this.colors.primary : this.colors.onSurfaceVariant)
          }
          .height(28)
          .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .padding({ left: 10, right: 10 })
          .borderRadius(HMOS_RADIUS_CARD)
          .backgroundColor(this.bgColor === c.value
            ? Md3ColorScheme.withAlpha(this.colors.primary, 0.12)
            : this.colors.surfaceContainer)
          .margin({ right: 6, bottom: 6 })
          .onClick((): void => {
            this.bgColor = c.value;
            this.saveNumber('bgColor', c.value);
          })
          .hoverEffect(HoverEffect.Highlight)
        }, (c: ColorOption) => `${c.value}`)
      }
      .width('100%')
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 头像 ─────────── */

  @Builder
  avatarCard() {
    Column() {
      Text('头像')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .width('100%')
        .margin({ bottom: 8 })

      this.sliderRow('圆角', `${this.avatarRadius}`, this.avatarRadius, 0, 100, (v: number): void => {
        this.avatarRadius = Math.round(v);
        this.saveNumber('avatarRadius', this.avatarRadius);
      })
      this.sliderRow('大小', `${this.avatarScale}%`, this.avatarScale, 0, 100, (v: number): void => {
        this.avatarScale = Math.round(v);
        this.saveNumber('avatarScale', this.avatarScale);
      })
      this.sliderRow('横向偏移', `${this.avatarDx}`, this.avatarDx, -12, 12, (v: number): void => {
        this.avatarDx = Math.round(v);
        this.saveNumber('avatarDx', this.avatarDx);
      })
      this.sliderRow('纵向偏移', `${this.avatarDy}`, this.avatarDy, -12, 12, (v: number): void => {
        this.avatarDy = Math.round(v);
        this.saveNumber('avatarDy', this.avatarDy);
      })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 显示项 ─────────── */

  @Builder
  visibilityCard() {
    Column() {
      Text('显示内容')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .width('100%')
        .margin({ bottom: 4 })
      Text('关掉的那一栏连宽度一起省掉（不是画了再藏），胶囊会更短')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 8 })

      this.switchRow('显示头像', this.showAvatar, (v: boolean): void => {
        this.showAvatar = v;
        this.saveBool('showAvatar', v);
      })
      this.switchRow('显示角色名', this.showName, (v: boolean): void => {
        this.showName = v;
        this.saveBool('showName', v);
      })
      this.switchRow('显示音色池', this.showPool, (v: boolean): void => {
        this.showPool = v;
        this.saveBool('showPool', v);
      })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  sliderRow(label: string, valueText: string, value: number, min: number, max: number,
    onChange: (v: number) => void) {
    Column() {
      Row() {
        Text(label)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        Text(valueText)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
      }
      .width('100%')
      Slider({ value: value, min: min, max: max, step: 1 })
        .width('100%')
        .blockColor(this.colors.primary)
        .selectedColor(this.colors.primary)
        .trackColor(this.colors.surfaceContainerHigh)
        .onChange((v: number): void => {
          onChange(v);
        })
    }
    .width('100%')
    .margin({ bottom: 6 })
  }

  @Builder
  switchRow(label: string, checked: boolean, onChange: (v: boolean) => void) {
    Row() {
      Text(label)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: checked })
        .selectedColor(switchSelectedColor(this.colors))
        .switchPointColor(switchPointColor(this.colors))
        .switchStyle(switchStyleFor(this.colors))
        .onChange((isOn: boolean): void => {
          onChange(isOn);
        })
    }
    .width('100%')
    .constraintSize({ minHeight: HMOS_TOUCH_TARGET_MIN })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  noteCard() {
    Column() {
      Text('说明')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.tertiary)
        .width('100%')
        .margin({ bottom: 4 })
      Text('· 胶囊是朗读时的悬浮播控条；本页样式即时作用于朗读悬浮胶囊\n'
        + '· 底色选「跟随主题」时沿用正文反色派生的淡底，深浅色自动适配\n'
        + '· 夜间底色在深色主题下生效；背景图暂未提供选择器\n'
        + '· 关闭头像时保留一个播放/暂停小按钮，避免无法展开播控')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .lineHeight(17)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }
}
