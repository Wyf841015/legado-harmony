/**
 * 视频播放页（书籍详情 → 视频章节 / 上游 MainRouteVideoPlay）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/book/read/VideoPlayActivity.kt
 *
 * 说明：上游用 ExoPlayer + WebView 兜底；鸿蒙侧用系统 Video 组件，
 * 章节 url 直接是媒体地址时播放；若是网页地址（需从页面里抽流地址），
 * 本页明确提示并给出地址，不做「黑屏转圈」的假播放。
 *
 * 未覆盖（如实标注）：播放进度记忆、倍速、字幕、WebView 抽流。
 */
import { HIcon } from '../ui/HarmonyIcon';
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { BookChapterDao } from '../data/dao/BookChapterDao';
import { BookChapter } from '../core/BookChapter';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L, HMOS_FONT_BODY_M,
  HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 常见媒体扩展名（用于判断「是不是能直接播的地址」） */
const MEDIA_HINTS: string[] = ['.mp4', '.m3u8', '.flv', '.mkv', '.webm', '.mov', '.ts', '.mpd'];

function looksLikeMedia(url: string): boolean {
  const lower: string = url.toLowerCase();
  for (let i = 0; i < MEDIA_HINTS.length; i++) {
    if (lower.indexOf(MEDIA_HINTS[i]) >= 0) {
      return true;
    }
  }
  return false;
}

class VideoParams {
  bookUrl: string = '';
  chapterIndex: number = 0;
  chapterTitle: string = '';
}

@Entry
@Component
struct VideoPlayPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private bookUrl: string = '';
  @State private chapterIndex: number = 0;
  @State private chapterTitle: string = '';
  @State private mediaUrl: string = '';
  @State private playable: boolean = false;
  @State private isLoading: boolean = true;
  @State private errorText: string = '';

  private chapterDao: BookChapterDao | null = null;

  aboutToAppear(): void {
    const params = router.getParams() as VideoParams;
    if (params !== undefined && params !== null) {
      this.bookUrl = params.bookUrl !== undefined ? params.bookUrl : '';
      this.chapterIndex = params.chapterIndex !== undefined ? params.chapterIndex : 0;
      this.chapterTitle = params.chapterTitle !== undefined ? params.chapterTitle : '';
    }
    if (this.bookUrl.length === 0) {
      this.errorText = '缺少 bookUrl 参数';
      this.isLoading = false;
      return;
    }
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.chapterDao = new BookChapterDao(store);
      return this.chapterDao.getChapterByIndex(this.bookUrl, this.chapterIndex);
    }).then((c: BookChapter | null) => {
      if (c === null) {
        this.errorText = '章节不存在';
        return;
      }
      if (this.chapterTitle.length === 0) {
        this.chapterTitle = c.title;
      }
      const url: string = c.url.length > 0 ? c.url : c.baseUrl;
      this.mediaUrl = url;
      if (url.length === 0) {
        this.errorText = '这一章没有媒体地址';
      } else if (!looksLikeMedia(url)) {
        this.errorText = '这一章的地址不像媒体文件，需要先从网页里抽取流地址（本工程尚未移植该抽取）';
      } else {
        this.playable = true;
      }
    }).catch((e: Error) => {
      this.errorText = e.message;
    }).finally(() => {
      this.isLoading = false;
    });
  }

  build() {
    Column() {
      this.topBar()

      if (this.isLoading) {
        Column() {
          Text('加载中…')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else if (this.playable) {
        Column() {
          Video({ src: this.mediaUrl })
            .width('100%')
            .height('auto')
            .aspectRatio(16 / 9)
            .controls(true)
            .autoPlay(false)
            .objectFit(ImageFit.Contain)
            .backgroundColor(Color.Black)
            .borderRadius(HMOS_RADIUS_CARD)
            .onError((): void => {
              this.errorText = '播放失败：地址可能已失效，或需要登录/Referer';
              this.playable = false;
            })
          Text(this.mediaUrl)
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 8 })
        }
        .width('100%')
        .padding(HMOS_MARGIN_SIDE)
      } else {
        Column() {
          Text('\u25B6')
            .fontSize(48)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ bottom: 12 })
          Text(this.errorText.length > 0 ? this.errorText : '无法播放')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurfaceVariant)
            .textAlign(TextAlign.Center)
          if (this.mediaUrl.length > 0) {
            Text(this.mediaUrl)
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(this.colors.onSurfaceVariant)
              .maxLines(4)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .textAlign(TextAlign.Center)
              .width('100%')
              .margin({ top: 12 })
              .padding(HMOS_GAP_CARD)
              .borderRadius(HMOS_RADIUS_CARD)
              .backgroundColor(this.colors.surfaceContainerLow)
              .copyOption(CopyOptions.LocalDevice)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .padding(HMOS_MARGIN_SIDE)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.background)
  }

  @Builder
  topBar() {
    Row() {
      HIcon({ name: 'back', iconSize: 24, color: $r('app.color.font_primary') })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .accessibilityDescription('返回')
        .onClick((): void => {
          router.back();
        })
      Column() {
        Text(this.chapterTitle.length > 0 ? this.chapterTitle : '视频播放')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text('视频章节')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 4 })
    }
    .width('100%')
    .height(HMOS_TITLE_BAR_HEIGHT)
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.colors.surface)
    .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))
  }
}
