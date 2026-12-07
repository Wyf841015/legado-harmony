/**
 * TTS 缓存（设置 → 更多 → 语音设置 → 朗读缓存 / 上游 MainRouteTtsCache）。
 *
 * 迁移来源（GPL-3.0，legado 上游 HapeLee/legado-with-MD3）：
 *   ui/book/readAloud/TtsCacheActivity.kt（MainRouteTtsCache）
 *
 * 与「缓存管理」页的区别（重要，两者不重复）：
 *   · CacheManagePage 管**章节正文缓存**（章节文本，进 DB 统计，按书聚合）
 *   · 本页管**朗读音频缓存**（合成出来的 mp3 片段，纯文件，不进 DB）
 *   上游也是两套独立实现，因为一个是文本一个是大块二进制，生命周期完全不同。
 *
 * 数据来源：readaloud/SpeechCache（stats / clear），由
 *   readaloud/FileSpeechCacheStore.createFileSpeechCache() 装配出文件后端。
 *   stats 返回 { entries, bytes, hits, misses }，命中率 = hits / (hits + misses)。
 *
 * 说明：不提供「按文件逐个删」——朗读缓存是按内容哈希寻址的音频片段，
 *   单条删没有意义（下次读同一段又会合成）。只给「看占用」和「一把清空」。
 */
import { router } from '@kit.ArkUI';
import { ToastHelper } from '../ui/ToastHelper';
import { SpeechCache, SpeechCacheStats } from '../readaloud/SpeechCache';
import { createFileSpeechCache } from '../readaloud/FileSpeechCacheStore';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_FONT_DISPLAY_S,
  HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON, HMOS_RADIUS_TAG
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 字节数 → 自适应单位 */
function sizeText(bytes: number): string {
  if (bytes <= 0) {
    return '0 B';
  }
  if (bytes < 1024) {
    return `${bytes} B`;
  }
  const kb: number = bytes / 1024;
  if (kb < 1024) {
    return `${kb.toFixed(1)} KB`;
  }
  const mb: number = kb / 1024;
  if (mb < 1024) {
    return `${mb.toFixed(1)} MB`;
  }
  return `${(mb / 1024).toFixed(2)} GB`;
}

@Entry
@Component
struct TtsCachePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private entries: number = 0;
  @State private bytes: number = 0;
  @State private hits: number = 0;
  @State private misses: number = 0;
  @State private sizeDisplay: string = '0 B';
  @State private isLoading: boolean = true;
  @State private loadError: string = '';
  @State private showConfirm: boolean = false;
  @State private lastCleared: number = -1;

  private cache: SpeechCache | null = null;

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
    this.refresh();
  }

  aboutToAppear(): void {
    this.cache = createFileSpeechCache();
    this.refresh();
  }

  private refresh(): void {
    if (this.cache === null) {
      return;
    }
    this.isLoading = true;
    this.loadError = '';
    this.cache.stats().then((s: SpeechCacheStats): void => {
      this.entries = s.entries;
      this.bytes = s.bytes;
      this.hits = s.hits;
      this.misses = s.misses;
      this.sizeDisplay = sizeText(s.bytes);
      this.isLoading = false;
    }).catch((e: Error): void => {
      this.loadError = e.message;
      this.isLoading = false;
    });
  }

  /** 命中率百分比（无访问时显示 —） */
  private hitRateText(): string {
    const total: number = this.hits + this.misses;
    if (total <= 0) {
      return '—';
    }
    return `${Math.round(this.hits * 100 / total)}%`;
  }

  private doClear(): void {
    if (this.cache === null) {
      return;
    }
    this.showConfirm = false;
    this.cache.clear().then((removed: number): void => {
      this.lastCleared = removed;
      ToastHelper.short(`已清除 ${removed} 个朗读缓存片段`);
      this.refresh();
    }).catch((e: Error): void => {
      ToastHelper.short(`清除失败：${e.message}`);
    });
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  /**
   * 返回键：逐层关闭自绘弹窗，都关完了才交还系统。
   *
   * 自绘 Overlay 不进系统弹窗栈，不拦截的话按返回会直接退出当前页，
   * 用户看着像「取消了」，其实页面已经退了 —— 这是 33 个有弹窗的页面共同的坑。
   */
  onBackPress(): boolean {
    if (this.showConfirm) {
      this.showConfirm = false;
      return true;
    }
    return false;
  }

  build() {
    Stack() {
      Navigation() {
        Column() {

          Scroll() {
            Column() {
              this.usageCard()
              this.actionCard()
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
      .title('TTS 缓存', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.showConfirm) {
        this.confirmOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Stack() {
          HIcon({ name: 'refresh', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .accessibilityDescription('刷新统计')
        .onClick((): void => {
          this.refresh();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  @Builder
  usageCard() {
    Column() {
      Row() {
        Column() {
          Text(this.isLoading ? '…' : this.sizeDisplay)
            .fontSize(HMOS_FONT_DISPLAY_S)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.colors.primary)
          Text('朗读音频占用')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Column() {
          Text(this.isLoading ? '…' : `${this.entries}`)
            .fontSize(HMOS_FONT_DISPLAY_S)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.colors.onSurface)
          Text('缓存片段')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')

      Divider()
        .color(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08))
        .margin({ top: 12, bottom: 10 })

      Row() {
        Text('命中率')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .layoutWeight(1)
        Text(this.hitRateText())
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
      }
      .width('100%')
      Row() {
        Text('命中 / 未命中')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .layoutWeight(1)
        Text(`${this.hits} / ${this.misses}`)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
      }
      .width('100%')
      .margin({ top: 6 })

      if (this.loadError.length > 0) {
        Text(this.loadError)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.error)
          .width('100%')
          .margin({ top: 8 })
      }
      if (this.lastCleared >= 0) {
        Text(`上次清除：${this.lastCleared} 个片段`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.tertiary)
          .width('100%')
          .margin({ top: 8 })
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  actionCard() {
    Column() {
      Row() {
        Column() {
          Text('清除朗读缓存')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.entries > 0 ? this.colors.error : this.colors.onSurfaceVariant)
          Text(this.entries > 0
            ? `将释放约 ${this.sizeDisplay}，下次朗读会重新合成`
            : '当前没有可清除的缓存')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        if (this.entries > 0) {
          Text('清除')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.onError)
            .height(30)
            .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .padding({ left: 14, right: 14 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(this.colors.error)
            .onClick((): void => {
              this.showConfirm = true;
            })
            .hoverEffect(HoverEffect.Highlight)
        }
      }
      .width('100%')
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  noteCard() {
    Column() {
      Text('说明')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.tertiary)
        .width('100%')
        .margin({ bottom: 4 })
      Text('· 这里是「朗读音频」缓存，和「缓存管理」里的章节正文是两回事\n'
        + '· 音频按内容哈希寻址，同一段文字重复朗读会直接复用\n'
        + '· 清除只影响下次朗读的首句速度，不丢书签与进度\n'
        + '· 命中率低说明文本改动频繁（每段都重新合成）')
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

  @Builder
  confirmOverlay() {
    Column() {
      Column() {
        Text('清除朗读缓存')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(`将删除 ${this.entries} 个音频片段（约 ${this.sizeDisplay}）。\n下次朗读会重新合成，书籍进度与书签不受影响。`)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ bottom: 16 })
        Row() {
          Text('取消')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.primary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
            .onClick((): void => {
              this.showConfirm = false;
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('清除')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onError)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.error)
            .margin({ left: 12 })
            .onClick((): void => {
              this.doClear();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
      }
      .width('82%')
      .padding(HMOS_MARGIN_SIDE)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
  }
}
