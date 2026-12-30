/**
 * 多角色识别符号配置页（对照上游 ui/book/readaloud/cast/MultiRoleRecognitionScreen.kt）。
 *
 * 配置四个符号：角色名包裹（起/止）+ 声音池分隔（起/止），例如
 *   `<<张三（男青年）>>说道：「来了。」`
 * 改完立即整组校验，非法保留原值并给原因，合法才落盘（与上游 CastSyntaxStore.save 同语义）。
 */
import { common } from '@kit.AbilityKit';
import { ToastHelper } from '../ui/ToastHelper';
import { AppPrefs } from '../utils/AppPrefs';
import {
  CastSyntaxConfig, CastSyntaxError, CAST_SYMBOL_MAX_CHARS,
  DEFAULT_MARK_START, DEFAULT_MARK_END, DEFAULT_POOL_START, DEFAULT_POOL_END,
  validateCastSyntax, castSyntaxErrorText, previewTextOf, encodeCastSyntax, decodeCastSyntax,
  isDefaultCastSyntax
} from '../core/CastSyntax';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_RADIUS_TAG, HMOS_RADIUS_FULL,
  HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S,
  HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { AppButton, APP_BTN_LG, APP_BTN_TEXT } from '../ui/AppButton';
import { HIconButton } from '../ui/AppTopBar';
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** preferences key（与上游 cast_prefs 对应） */
export const CAST_SYNTAX_KEY: string = 'castSyntax';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct MultiRoleRecognitionPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private markStart: string = DEFAULT_MARK_START;
  @State private markEnd: string = DEFAULT_MARK_END;
  @State private poolStart: string = DEFAULT_POOL_START;
  @State private poolEnd: string = DEFAULT_POOL_END;
  @State private errorText: string = '';

  aboutToAppear(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    AppPrefs.getString(ctx, CAST_SYNTAX_KEY, '').then((text: string) => {
      const config: CastSyntaxConfig = decodeCastSyntax(text);
      this.markStart = config.markStart;
      this.markEnd = config.markEnd;
      this.poolStart = config.poolStart;
      this.poolEnd = config.poolEnd;
    }).catch((): void => {});
  }

  private current(): CastSyntaxConfig {
    return new CastSyntaxConfig(this.markStart, this.markEnd, this.poolStart, this.poolEnd);
  }

  /** 改动后整组校验 + 合法即保存（上游每次改动都走这条路） */
  private commit(): void {
    const config: CastSyntaxConfig = this.current();
    const error: CastSyntaxError = validateCastSyntax(config);
    if (error !== CastSyntaxError.NONE) {
      this.errorText = castSyntaxErrorText(error);
      return;
    }
    this.errorText = '';
    const ctx = getContext(this) as common.UIAbilityContext;
    AppPrefs.setString(ctx, CAST_SYNTAX_KEY, encodeCastSyntax(config)).catch((): void => {});
  }

  private resetToDefault(): void {
    this.markStart = DEFAULT_MARK_START;
    this.markEnd = DEFAULT_MARK_END;
    this.poolStart = DEFAULT_POOL_START;
    this.poolEnd = DEFAULT_POOL_END;
    this.errorText = '';
    this.commit();
    ToastHelper.short('已恢复默认符号');
  }

  /**
   * 标题栏右侧菜单。
   *
   * 原来这里是自绘顶栏（Row + 返回键 + 标题 + 恢复默认）。
   * 自绘顶栏拿不到系统返回手势/标题动效，且 `.systemMaterial()` 挂在普通 Row 上
   * **不生效**（系统日志 `Material inactive: out of scope`）。
   * 改为 Navigation 标题栏承载：标题走 `.title()`、右侧操作走 `.menus()`，
   * 材质挂在 title 的 options 上才真正生效。
   */
  @Builder
  navMenus() {
    Row({ space: 4 }) {
      HIconButton({
        name: 'refresh',
        iconColor: this.colors.onSurface,
        description: '恢复默认符号',
        onTap: (): void => {
          this.resetToDefault();
        }
      })
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  @Builder
  symbolField(label: string, hint: string, value: string, onChange: (v: string) => void) {
    Column() {
      Text(label)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
      TextInput({ text: value, placeholder: hint })
        .height(40)
        .fontSize(HMOS_FONT_BODY_S)
        .maxLength(CAST_SYMBOL_MAX_CHARS)
        .margin({ top: 4 })
        .onChange((v: string): void => {
          onChange(v);
        })
    }
    .width('100%')
    .margin({ bottom: 10 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  formCard() {
    Column() {
      Text('符号')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.tertiary)
        .width('100%')
        .margin({ bottom: 8 })

      this.symbolField('角色名起始符', DEFAULT_MARK_START, this.markStart, (v: string): void => {
        this.markStart = v;
        this.commit();
      })
      this.symbolField('角色名结束符', DEFAULT_MARK_END, this.markEnd, (v: string): void => {
        this.markEnd = v;
        this.commit();
      })
      this.symbolField('声音池起始符', DEFAULT_POOL_START, this.poolStart, (v: string): void => {
        this.poolStart = v;
        this.commit();
      })
      this.symbolField('声音池结束符', DEFAULT_POOL_END, this.poolEnd, (v: string): void => {
        this.poolEnd = v;
        this.commit();
      })

      if (this.errorText.length > 0) {
        Text(this.errorText)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.error)
          .width('100%')
          .padding(8)
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.10))
      } else {
        Text(isDefaultCastSyntax(this.current()) ? '当前是默认符号' : '已保存（下次朗读生效）')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  previewCard() {
    Column() {
      Text('预览')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.tertiary)
        .width('100%')
        .margin({ bottom: 6 })
      Text(previewTextOf(this.current()))
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .width('100%')
        .lineHeight(20)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  helpCard() {
    Column() {
      Text('怎么用')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.tertiary)
        .width('100%')
        .margin({ bottom: 6 })
      Text('正文里按这套符号写角色，朗读时会按角色取音色池：\n'
        + `${this.markStart}张三${this.poolStart}男青年${this.poolEnd}${this.markEnd}说道：「来了。」\n\n`
        + '· 名字里不能出现这些符号本身，否则标记会解析错\n'
        + `· 单个符号最多 ${CAST_SYMBOL_MAX_CHARS} 个字符\n`
        + '· 声音池可省略，只写角色名也能按角色配音')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .lineHeight(18)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(HorizontalAlign.Start)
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
            this.formCard()
            this.previewCard()
            this.helpCard()
            Blank().height(HMOS_GAP_SECTION)
          }
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Auto)
        .align(Alignment.Top)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title('多角色识别符号', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
