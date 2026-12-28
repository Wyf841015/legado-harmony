/**
 * 书封组件：独立 @State 管理加载状态，解决「封面不显示 / 占位图不消失」。
 *
 * 以前把色块占位和 Image 叠在 Stack 里：Image 加载失败时透明，
 * 底下色块露出来像「默认图标没消失」。这里用 onError/onComplete 切换状态：
 *   · 加载中/失败 → 显示色块 + 书名首字
 *   · 成功 → 只显示 Image（占位被移除）
 */

import { common } from '@kit.AbilityKit';
import { Md3ColorScheme } from '../theme/ThemeTokens';
import { CoverAlbumRuntime, COVER_ALBUM_VERSION_KEY } from '../service/CoverAlbumRuntime';
import { HMOS_RADIUS_SMALL, HMOS_FONT_SUBTITLE_L } from '../theme/HmosTokens';

function _isDarkColor(color: number): boolean {
  const r: number = (color >> 16) & 0xFF;
  const g: number = (color >> 8) & 0xFF;
  const b: number = color & 0xFF;
  return (r * 0.299 + g * 0.587 + b * 0.114) / 255 < 0.5;
}

@Component
export struct BookCoverView {
  @Prop url: string = '';
  @Prop title: string = '';
  @Prop colors: Md3ColorScheme;
  @Prop coverWidth: number = 58;
  @Prop coverHeight: number = 78;
  /**
   * 跨页共享转场 id。搜索结果传 bookUrl，详情页封面用同一个 id 接住。
   * 默认空串：其他调用方不传时系统忽略该转场，不影响既有页面。
   */
  @Prop sharedId: string = '';

  /** 0=加载中 1=成功 2=失败 */
  @State private state: number = 0;
  /** 无封面 URL 时，默认封面相册随机取到的本地封面 */
  @State private fallbackUrl: string = '';
  @StorageLink(COVER_ALBUM_VERSION_KEY) @Watch('onCoverAlbumChanged')
  private coverAlbumVer: number = 0;

  aboutToAppear(): void {
    this.reloadFallback();
  }

  private onCoverAlbumChanged(): void {
    this.reloadFallback();
  }

  private reloadFallback(): void {
    if (this.effectiveUrl().length > 0) {
      return;
    }
    CoverAlbumRuntime.ensureLoaded(getContext(this) as common.Context).then((): void => {
      if (this.effectiveUrl().length > 0) {
        return;
      }
      const dark: boolean = _isDarkColor(this.colors.surface);
      this.fallbackUrl = CoverAlbumRuntime.defaultCoverFor(this.title, dark);
    }).catch((): void => {
    });
  }

  private effectiveUrl(): string {
    return this.effectiveUrl().length > 0 ? this.url : this.fallbackUrl;
  }

  build() {
    Stack() {
      if (this.state !== 1 && this.effectiveUrl().length > 0) {
        // 加载中/失败占位：色块 + 首字
        Column() {
          Text(this.title.length > 0 ? this.title.substring(0, 1) : '书')
            .fontSize(HMOS_FONT_SUBTITLE_L)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.colors.primary)
        }
        .width('100%')
        .height('100%')
        .borderRadius(HMOS_RADIUS_SMALL)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .justifyContent(FlexAlign.Center)
      } else if (this.effectiveUrl().length === 0) {
        // 无封面 URL：常驻占位
        Column() {
          Text(this.title.length > 0 ? this.title.substring(0, 1) : '书')
            .fontSize(HMOS_FONT_SUBTITLE_L)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.colors.primary)
        }
        .width('100%')
        .height('100%')
        .borderRadius(HMOS_RADIUS_SMALL)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .justifyContent(FlexAlign.Center)
      }

      if (this.effectiveUrl().length > 0 && this.state !== 2) {
        Image(this.effectiveUrl())
          .width('100%')
          .height('100%')
          // 必须限死解码尺寸：不设 sourceSize 时 ArkUI 按**原始像素**解码，
          // 搜索结果里几百上千张书源封面（常见 800×1200 甚至更大）滚动时
          // 内存会翻到几百 MB，直接 OOM 闪退。
          // sourceSize 单位是 vp（不是 px）：传 vp 才是「按显示尺寸解码」，
          // 传像素值等于把解码尺寸乘上屏幕密度，反而更大。
          .sourceSize({ width: this.coverWidth, height: this.coverHeight })
          .borderRadius(HMOS_RADIUS_SMALL)
          .objectFit(ImageFit.Cover)
          .syncLoad(false)
          .onComplete((): void => { this.state = 1; })
          .onError((): void => { this.state = 2; })
      }
    }
    .width(this.coverWidth)
    .height(this.coverHeight)
    .clip(true)
    // 读屏时给封面一个语义：否则搜索/书架里大量书封会被读成无意义的「图片」。
    .accessibilityDescription(this.title.length > 0 ? this.title + '封面' : '书籍封面')
    // 空 id 时系统忽略，等价于没有转场；Static 只做透明度过渡，不改几何位置，
    // 对 router 页面最保守，不会把列表小封面硬拉到详情大封面的尺寸造成跳变。
    .sharedTransition(this.sharedId, { type: SharedTransitionEffectType.Static })
  }
}
