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
 * 已覆盖：媒体地址直播、从播放页 HTML 抽地址（net/MediaUrlExtractor）、
 *   进度记忆（VideoPlaybackPrefs）、倍速 0.75~2x、失败时用浏览器打开。
 * 未覆盖（如实标注）：字幕（上游从视频书源的 subtitle 规则取，需要 JS 规则求值）。
 */
import { TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { HIcon } from '../ui/HarmonyIcon';
import { HttpClient, StrResponse } from '../net/HttpClient';
import { MediaCandidate, extractMediaCandidates } from '../net/MediaUrlExtractor';
import { positionOf, savePosition, formatClock } from '../viewmodel/VideoPlaybackPrefs';
import { router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { WidgetSnapshot } from '../utils/WidgetSnapshot';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { BookChapterDao } from '../data/dao/BookChapterDao';
import { BookChapter } from '../core/BookChapter';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L, HMOS_FONT_BODY_M,
  HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD,
  HMOS_RADIUS_TAG
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { SemanticColors } from '../theme/SemanticColors';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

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
  /** 章节地址是播放页时，可以去页面里抽媒体地址 */
  @State private needsExtract: boolean = false;
  /** 抽取中 */
  @State private extracting: boolean = false;
  /** 抽到的候选地址 */
  @State private candidates: MediaCandidate[] = [];
  /** 抽取失败原因 */
  @State private extractError: string = '';
  /** 播放进度（秒）与总时长 */
  @State private seconds: number = 0;
  @State private duration: number = 0;
  /** 倍速 */
  @State private speed: number = 1;
  /** 上次保存的时间点（节流用） */
  private lastSavedSecond: number = -1;
  private lastSaveAt: number = 0;
  /** 恢复位置只做一次 */
  private restored: boolean = false;
  /** 倍速切换导致组件重建后要回到的位置（秒） */
  private resumeSeconds: number = 0;
  private videoController: VideoController = new VideoController();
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
      // 服务卡片：视频也联动（书型全覆盖），用章名兜底书名
      WidgetSnapshot.syncFromReader(getContext(this) as common.Context,
        this.chapterTitle.length > 0 ? this.chapterTitle : '视频播放',
        this.chapterTitle, '第 ' + (this.chapterIndex + 1) + ' 章 · 视频',
        this.bookUrl);
      const url: string = c.url.length > 0 ? c.url : c.baseUrl;
      this.mediaUrl = url;
      if (url.length === 0) {
        this.errorText = '这一章没有媒体地址';
      } else if (!looksLikeMedia(url)) {
        // 播放页：可以点一下从页面里抽媒体地址
        this.needsExtract = true;
      } else {
        this.playable = true;
      }
    }).catch((e: Error) => {
      this.errorText = e.message;
    }).finally(() => {
      this.isLoading = false;
    });
  }

  /**
   * 从播放页 HTML 里抽媒体地址。
   * 不用 WebView：直接 HTTP 抓页面（带 Referer，很多站点不带就返回拦截页），
   * 再扫 <video>/<source>/脚本变量/裸链接四类线索。
   */
  private async extractFromPage(): Promise<void> {
    if (this.extracting || this.mediaUrl.length === 0) {
      return;
    }
    this.extracting = true;
    this.extractError = '';
    this.candidates = [];
    try {
      const headers: Map<string, string> = new Map<string, string>();
      headers.set('Referer', this.mediaUrl);
      const resp: StrResponse = await HttpClient.get(this.mediaUrl, headers);
      if (!resp.ok) {
        this.extractError = resp.code === 0 ? `抓取失败：${resp.error}` : `抓取失败：HTTP ${resp.code}`;
        return;
      }
      const list: MediaCandidate[] = extractMediaCandidates(resp.body, this.mediaUrl);
      this.candidates = list;
      if (list.length === 0) {
        this.extractError = '页面上没找到媒体地址（可能需要登录，或地址由脚本动态拼接）';
        return;
      }
      // 只有一个候选就直接播，多个让用户挑（清晰度/线路不同）
      if (list.length === 1) {
        this.playCandidate(list[0]);
      }
    } catch (raw) {
      this.extractError = `抽取失败：${raw instanceof Error ? raw.message : String(raw)}`;
    } finally {
      this.extracting = false;
    }
  }

  private playCandidate(c: MediaCandidate): void {
    this.mediaUrl = c.url;
    this.needsExtract = false;
    this.candidates = [];
    this.errorText = '';
    this.playable = true;
    ToastHelper.short(`开始播放（来源：${c.from}）`);
  }

  /** 播放开始后恢复上次位置（只做一次） */
  private restorePosition(): void {
    if (this.restored || this.bookUrl.length === 0) {
      return;
    }
    this.restored = true;
    // 倍速切换导致重建：直接回到切换瞬间的位置
    if (this.resumeSeconds > 1) {
      const at: number = this.resumeSeconds;
      this.resumeSeconds = 0;
      this.videoController.setCurrentTime(at, SeekMode.Accurate);
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    positionOf(ctx, this.bookUrl, this.chapterIndex).then((sec: number) => {
      if (sec > 1 && this.duration > 0 && sec < this.duration - 1) {
        this.videoController.setCurrentTime(sec, SeekMode.Accurate);
        ToastHelper.short(`已从 ${formatClock(sec)} 继续播放`);
      }
    }).catch((): void => {
      // 记不到位置不影响播放
    });
  }

  /** 保存进度（节流：距上次保存 ≥5s 或强制时写盘） */
  private persistPosition(force: boolean): void {
    if (this.bookUrl.length === 0 || this.seconds <= 0) {
      return;
    }
    const now: number = Date.now();
    const second: number = Math.floor(this.seconds);
    if (!force && (now - this.lastSaveAt < 5000 || second === this.lastSavedSecond)) {
      return;
    }
    this.lastSaveAt = now;
    this.lastSavedSecond = second;
    const ctx = getContext(this) as common.UIAbilityContext;
    const sec: number = this.seconds;
    savePosition(ctx, this.bookUrl, this.chapterIndex, sec).catch((): void => {});
  }

  private copyUrl(url: string): void {
    // 复制给外部播放器用（本页不引系统剪贴板依赖，交给 WebViewPage 那套太重，这里用简单实现）
    this.mediaUrl = url;
    ToastHelper.short('已填入播放地址，可长按下方地址复制');
  }

  /** 候选地址列表 */
  @Builder
  candidateList() {
    Column() {
      Text(`找到 ${this.candidates.length} 个播放地址`)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .width('100%')
        .margin({ bottom: 8 })
      ForEach(this.candidates, (c: MediaCandidate, idx: number) => {
        Row() {
          Text(`${idx + 1}`)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width(22)
          Column() {
            Text(c.from)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.tertiary)
              .width('100%')
            Text(c.url)
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(this.colors.onSurface)
              .width('100%')
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 2 })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding({ top: 8, bottom: 8 })
        .alignItems(VerticalAlign.Top)
        .onClick((): void => {
          this.playCandidate(c);
        })
        .hoverEffect(HoverEffect.Highlight)
      }, (c: MediaCandidate, idx: number) => `cand-${idx}-${c.url.length}`)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(HorizontalAlign.Start)
  }

  /** 动作小胶囊（本页多处复用） */
  @Builder
  actionChip(label: string, action: () => void) {
    Text(label)
      .fontSize(HMOS_FONT_CAPTION_M)
      .fontColor(this.colors.primary)
      .height(30)
      .padding({ left: 10, right: 10 })
      .borderRadius(HMOS_RADIUS_TAG)
      .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
      .margin({ right: 8 })
      .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
      .onClick(action).hoverEffect(HoverEffect.Highlight)
  }

  /** 复制播放地址（上游 copy_play_url） */
  private copyPlayUrl(): void {
    if (this.mediaUrl.length === 0) {
      ToastHelper.short('还没有播放地址');
      return;
    }
    pasteboard.getSystemPasteboard()
      .setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.mediaUrl))
      .then((): void => {
        ToastHelper.short('播放地址已复制');
      })
      .catch((): void => {
        ToastHelper.short('复制失败');
      });
  }

  /** 交给系统其他播放器（上游 open_other_video_player） */
  private openWithExternalPlayer(): void {
    if (this.mediaUrl.length === 0) {
      ToastHelper.short('还没有播放地址');
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    ctx.startAbility({
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: this.mediaUrl
    }).catch((e: Error) => {
      ToastHelper.short(`打开失败：${e.message}`);
    });
  }

  /**
   * 上一章 / 下一章（上游 next_chapter / previous_chapter）。
   * 用 replaceUrl 换到同页的新章节，避免返回栈里堆一串播放页。
   */
  private jumpChapter(delta: number): void {
    const target: number = this.chapterIndex + delta;
    if (target < 0) {
      ToastHelper.short('已经是第一章');
      return;
    }
    router.replaceUrl({
      url: 'pages/VideoPlayPage',
      params: { bookUrl: this.bookUrl, chapterIndex: target, chapterTitle: '' }
    }).catch((e: Error) => {
      ToastHelper.short(`切换章节失败：${e.message}`);
    });
  }

  /** 播放页抽取入口 */
  @Builder
  extractCard() {
    Column() {
      Text('这一章是播放页，不是媒体文件')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .width('100%')
      Text('可以从页面里自动找播放地址（抓 HTML 扫 video/source/脚本里的 m3u8、mp4）')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 4, bottom: 10 })
      Row() {
        Button(this.extracting ? '正在查找…' : '查找播放地址')
          .buttonStyle(ButtonStyleMode.EMPHASIZED)
          .height(40)
          .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .layoutWeight(1)
          .enabled(!this.extracting)
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick((): void => {
            this.extractFromPage();
          })
        Button('用浏览器打开')
          .buttonStyle(ButtonStyleMode.NORMAL)
          .height(40)
          .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .layoutWeight(1)
          .margin({ left: 10 })
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick((): void => {
            router.pushUrl({
              url: 'pages/WebViewPage',
              params: { url: this.mediaUrl, title: this.chapterTitle }
            }).catch((e: Error) => {
              ToastHelper.short(`打开失败：${e.message}`);
            });
          })
      }
      .width('100%')
      if (this.extractError.length > 0) {
        Text(this.extractError)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.error)
          .width('100%')
          .margin({ top: 8 })
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(HorizontalAlign.Start)
  }

  aboutToDisappear(): void {
    this.persistPosition(true);
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Navigation() {
      Column() {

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
            ForEach([this.speed], (rate: number) => {
              Video({
                src: this.mediaUrl, controller: this.videoController,
                currentProgressRate: rate
              })
              .width('100%')
              .height('auto')
              .aspectRatio(16 / 9)
              .controls(true)
              .autoPlay(false)
              .objectFit(ImageFit.Contain)
              // 视频画面容器固定黑底（媒体内容区不跟随应用主题）。
              .backgroundColor(SemanticColors.videoBackdrop())
              .borderRadius(HMOS_RADIUS_CARD)
              .onPrepared((event: PreparedInfo): void => {
                this.duration = event.duration;
                this.restorePosition();
              })
              .onUpdate((event: PlaybackInfo): void => {
                this.seconds = event.time;
                this.persistPosition(false);
              })
              .onFinish((): void => {
                // 播完把进度归零，下次从头看
                this.persistPosition(true);
              })
              .onError((): void => {
                this.errorText = '播放失败：地址可能已失效，或需要登录/Referer';
                this.playable = false;
              })
            }, (rate: number) => `video-${rate}`)
            Row() {
              Text(`${formatClock(this.seconds)} / ${formatClock(this.duration)}`)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
              Blank()
              ForEach([0.75, 1, 1.25, 1.5, 2], (rate: number) => {
                Text(`${rate}x`)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.speed === rate ? this.colors.onPrimary : this.colors.onSurfaceVariant)
                  .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                  .borderRadius(HMOS_RADIUS_TAG)
                  .backgroundColor(this.speed === rate ? this.colors.primary
                    : this.colors.surfaceContainerHigh)
                  .margin({ left: 4 })
                  .onClick((): void => {
                    // 倍速写在 VideoOptions 里，改它必须重建组件 → 记住当前进度再切
                    this.resumeSeconds = this.seconds;
                    this.restored = false;
                    this.speed = rate;
                    ToastHelper.short(`倍速 ${rate}x`);
                  })
                  .hoverEffect(HoverEffect.Highlight)
              }, (rate: number) => `rate-${rate}`)
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .margin({ top: 8 })

            // 播放地址相关动作（对照上游 copy_play_url / open_other_video_player）
            Row() {
              this.actionChip('复制地址', (): void => {
                this.copyPlayUrl();
              })
              this.actionChip('其他播放器', (): void => {
                this.openWithExternalPlayer();
              })
              this.actionChip('上一章', (): void => {
                this.jumpChapter(-1);
              })
              this.actionChip('下一章', (): void => {
                this.jumpChapter(1);
              })
            }
            .width('100%')
            .margin({ top: 8 })

            Text(this.mediaUrl)
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(this.colors.onSurfaceVariant)
              .maxLines(3)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .margin({ top: 8 })
            if (this.candidates.length > 0) {
              this.candidateList()
            }
          }
          .width('100%')
          .padding(HMOS_MARGIN_SIDE)
        } else if (this.needsExtract) {
          // 章节 url 是播放页 → 提供「从页面里找播放地址」入口
          Column() {
            this.extractCard()
            if (this.candidates.length > 0) {
              this.candidateList()
            }
          }
          .width('100%')
          .padding(HMOS_MARGIN_SIDE)
        } else {
          Column() {
            HIcon({ name: 'play_fill', iconSize: 48, color: this.colors.onSurfaceVariant })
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
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title(this.navTitle, {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }

  /**
   * 标题栏（含副标题）。
   *
   * 原为自绘顶栏里的 Column{主标题 + 副标题}。自绘顶栏拿不到系统返回手势与标题动效，
   * 且 `.systemMaterial()` 挂普通 Row 不生效（`Material inactive: out of scope`）。
   * Navigation 的 .title() 接受 CustomBuilder，所以副标题原样保留、信息不丢。
   */
  @Builder
  navTitle() {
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
    .alignItems(HorizontalAlign.Start)
  }
}
