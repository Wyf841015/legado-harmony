/**
 * 音频书播放页（上游 ui/book/audio/AudioPlayScreen.kt）。
 *
 * UI 对齐朗读页 ReadAloudPage 的沉浸式播放器骨架（封面 → 章节 → 倍速音量 →
 * 进度 → 5 键传输条 → 辅助栏），播放引擎用 AVPlayer 播网络音频（mp3/m4a/HLS）。
 *
 * 与朗读页的差异：朗读播 TTS 分片（可定位到"段"），音频书播可随机 seek 的
 * 时间轴音频（秒级 seek），所以进度条按秒、上一段/下一段映射为 ±15 秒。
 */
import { HIcon } from '../ui/HarmonyIcon';
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import media from '@ohos.multimedia.media';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { BookChapterDao } from '../data/dao/BookChapterDao';
import { BookChapter } from '../core/BookChapter';
import { Book } from '../core/Book';
import { BookSource } from '../core/BookSource';
import { BookSourceRepository } from '../data/repository/BookSourceRepository';
import { BookRepository } from '../data/repository/BookRepository';
import { HttpClient, StrResponse } from '../net/HttpClient';
import { MediaCandidate, extractMediaCandidates, looksLikeMediaUrl } from '../net/MediaUrlExtractor';
import { AudioResolveResult, resolveFromHtml } from '../net/AudioUrlResolver';
import { DEFAULT_SOURCE_UA } from '../rule/engine/SourceContext';
import { CookieStore } from '../net/CookieStore';
import { positionOf, savePosition, formatClock } from '../viewmodel/VideoPlaybackPrefs';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { LoadingView, LoadingState } from '../ui/LoadingView';
import { AppSlider, SliderChangeEvent } from '../ui/AppSlider';
import { HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M,
  HMOS_FONT_SUBTITLE_L, HMOS_FONT_TITLE_S, HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_MARGIN_SIDE,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD, HMOS_RADIUS_FULL, HMOS_RADIUS_SHEET, HMOS_RADIUS_TAG,
  HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_MEDIUM, MD3_RADIUS_LARGE,
  MD3_TOUCH_TARGET_MIN, MD3_ELEVATION_LEVEL1 } from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const SLEEP_OPTIONS: number[] = [0, 15, 30, 60];
const SPEEDS: number[] = [0.75, 1, 1.25, 1.5, 2];
/** UI 对齐朗读页的常量 */
const PAGE_PADDING: number = 16;
const SECTION_FONT_SIZE: number = 15;
const BODY_FONT_SIZE: number = 15;
const META_FONT_SIZE: number = 12;
const PARAGRAPH_GAP: number = 8;
const COVER_ASPECT: number = 0.72;
const CONTROL_BUTTON_MAIN_SIZE: number = 64;
const SECONDARY_TEXT_OPACITY: number = 0.62;
const DISABLED_OPACITY: number = 0.38;
const VOLUME_MIN: number = 0;
const VOLUME_MAX: number = 1;
const VOLUME_STEP: number = 0.05;
/** 上一段/下一段 = ±15 秒（音频可精确 seek） */
const SKIP_SECONDS: number = 15;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

function paramText(record: Record<string, ESObject> | null, key: string): string {
  if (record === null) {
    return '';
  }
  const v: ESObject = record[key];
  return (v === undefined || v === null) ? '' : `${v}`;
}

@Entry
@Component
struct AudioPlayPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private bookUrl: string = '';
  @State private chapterIndex: number = 0;
  @State private chapterTitle: string = '';
  @State private bookName: string = '';
  @State private bookAuthor: string = '';
  @State private coverUrl: string = '';
  @State private mediaUrl: string = '';
  @State private loading: boolean = true;
  @State private errorText: string = '';
  @State private playing: boolean = false;
  @State private prepared: boolean = false;
  @State private seconds: number = 0;
  @State private duration: number = 0;
  @State private speed: number = 1;
  @State private volume: number = 1;
  @State private seeking: number = 0;
  @State private dragging: boolean = false;
  @State private sleepPanelVisible: boolean = false;

  @State private sleepMinutes: number = 0;
  @State private sleepRemain: number = 0;
  private sleepTimer: number = -1;
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  private player: media.AVPlayer | null = null;
  private playerGeneration: number = 0;
  private requestHeaders: Map<string, string> = new Map<string, string>();
  private chapterDao: BookChapterDao | null = null;
  private lastSavedSecond: number = -1;
  private lastSaveAt: number = 0;
  private restored: boolean = false;

  aboutToAppear(): void {
    const params: ESObject = router.getParams();
    const record: Record<string, ESObject> | null =
      (params === undefined || params === null) ? null : params as Record<string, ESObject>;
    this.bookUrl = paramText(record, 'bookUrl');
    this.chapterTitle = paramText(record, 'chapterTitle');
    const idxText: string = paramText(record, 'chapterIndex');
    this.chapterIndex = idxText.length > 0 ? Number(idxText) : 0;
    this.boot();
  }

  aboutToDisappear(): void {
    this.cancelSleepTimer();
    this.persistPosition(true);
    this.releasePlayer();
  }

  onBackPress(): boolean {
    return false; // 音频继续播，由浮动条/通知栏控制
  }

  private async boot(): Promise<void> {
    if (this.bookUrl.length === 0) {
      this.errorText = '缺少书籍参数';
      this.loading = false;
      return;
    }
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      this.chapterDao = new BookChapterDao(store);
      const chapter: BookChapter | null =
        await this.chapterDao.getChapterByIndex(this.bookUrl, this.chapterIndex);
      if (chapter === null) {
        this.errorText = '章节不存在';
        return;
      }
      if (this.chapterTitle.length === 0) {
        this.chapterTitle = chapter.title;
      }
      // 加载书名/作者/封面（UI 对齐朗读页需要）
      try {
        const book: Book | null = await BookRepository.fromProvider().getBook(this.bookUrl);
        if (book !== null) {
          this.bookName = book.name;
          this.bookAuthor = book.author;
          this.coverUrl = book.customCoverUrl.length > 0 ? book.customCoverUrl : book.coverUrl;
        }
      } catch (e) {
        // 元数据拿不到不影响播放
      }
      const url: string = chapter.url.length > 0 ? chapter.url : chapter.baseUrl;
      if (url.length === 0) {
        this.errorText = '这一章没有音频地址';
        return;
      }
      let source: BookSource | null = null;
      let book: Book | null = null;
      try {
        book = await BookRepository.fromProvider().getBook(this.bookUrl);
        const origin: string = book === null ? '' : book.origin;
        if (origin.length > 0) {
          source = await BookSourceRepository.fromProvider().getSource(origin);
        }
      } catch (e) {
        source = null;
      }
      this.requestHeaders = this.buildHeaders(source, url);
      console.info(`[AudioPlay] boot url=${url} source=${source === null ? 'null' : source.getKey()} headers=${this.requestHeaders.size}`);

      if (looksLikeMediaUrl(url)) {
        console.info('[AudioPlay] 快速路径：媒体直链');
        this.mediaUrl = url;
        this.startPlayback();
        return;
      }
      const page: StrResponse = await this.fetchChapterPage(url);
      console.info(`[AudioPlay] 播放页抓取 ok=${page.ok} bodyLen=${page.body.length} code=${page.code}`);
      if (!page.ok || page.body.length === 0) {
        this.errorText = '播放页请求失败，可用浏览器打开试试';
        return;
      }
      let playUrl: string = '';
      if (source !== null && source.ruleContent.content.trim().length > 0) {
        const resolved: AudioResolveResult = resolveFromHtml(page.body, url, source, chapter, book);
        playUrl = resolved.playUrl;
        console.info(`[AudioPlay] 正文规则解析 playUrlLen=${playUrl.length} lyricLen=${resolved.lyric.length}`);
      }
      if (playUrl.length === 0) {
        const list: MediaCandidate[] = extractMediaCandidates(page.body, url);
        playUrl = list.length > 0 ? list[0].url : '';
        console.info(`[AudioPlay] 通用抽取候选=${list.length} playUrlLen=${playUrl.length}`);
      }
      if (playUrl.length === 0) {
        this.errorText = '这一章是播放页，且没找到音频地址（可用浏览器打开试试）';
        return;
      }
      console.info(`[AudioPlay] 起播 playUrl=${playUrl.substring(0, 160)}`);
      this.mediaUrl = playUrl;
      this.startPlayback();
    } catch (raw) {
      this.errorText = `加载失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
    } finally {
      this.loading = false;
    }
  }

  private buildHeaders(source: BookSource | null, pageUrl: string): Map<string, string> {
    const headers: Map<string, string> = source === null
      ? new Map<string, string>()
      : source.getHeaderMap(DEFAULT_SOURCE_UA, true);
    if (!headers.has('Referer')) {
      headers.set('Referer', pageUrl);
    }
    if (source !== null) {
      try {
        const cookie: string = CookieStore.getCookieSync(source.getKey());
        if (cookie.length > 0 && !headers.has('Cookie')) {
          headers.set('Cookie', cookie);
        }
      } catch (e) {
        // Cookie 读不到不影响播放
      }
    }
    return headers;
  }

  private async fetchChapterPage(pageUrl: string): Promise<StrResponse> {
    try {
      return await HttpClient.get(pageUrl, this.requestHeaders);
    } catch (e) {
      return { ok: false, code: 0, body: '', headers: new Map<string, string>(),
        finalUrl: pageUrl, error: `${e}`, cookies: '', charset: '', callTime: 0 };
    }
  }

  private prepareAndPlay(p: media.AVPlayer, gen: number): void {
    if (gen !== this.playerGeneration) {
      return;
    }
    const state: string = p.state;
    if (state === 'idle') {
      console.info(`[AudioPlay] prepareAndPlay gen=${gen} state=idle，等 initialized`);
      return;
    }
    if (state !== 'initialized' && state !== 'stopped') {
      console.info(`[AudioPlay] prepareAndPlay gen=${gen} 跳过 state=${state}`);
      return;
    }
    p.prepare().then((): void => {
      if (gen !== this.playerGeneration) {
        return;
      }
      console.info(`[AudioPlay] prepare() promise resolved gen=${gen} state=${p.state}`);
    }).catch((raw: ESObject): void => {
      const msg: string = `${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
      console.error(`[AudioPlay] prepare 失败 gen=${gen}: ${msg}`);
      this.errorText = `播放失败：${msg}`;
    });
  }

  private startPlayback(): void {
    const gen: number = ++this.playerGeneration;
    const headers: Record<string, string> = {};
    this.requestHeaders.forEach((value: string, key: string): void => {
      headers[key] = value;
    });
    console.info(`[AudioPlay] startPlayback gen=${gen} url=${this.mediaUrl.substring(0, 140)} headers=${Object.keys(headers).join(',')}`);
    media.createAVPlayer().then((created: media.AVPlayer): Promise<void> => {
      if (gen !== this.playerGeneration) {
        created.release().catch((): void => {});
        return Promise.reject(new Error('stale player'));
      }
      this.player = created;
      this.bindPlayerEvents(created, gen);
      const src: media.MediaSource = media.createMediaSourceWithUrl(this.mediaUrl, headers);
      if (this.mediaUrl.toLowerCase().indexOf('.m3u8') >= 0) {
        src.setMimeType(media.AVMimeTypes.APPLICATION_M3U8);
        console.info(`[AudioPlay] setMimeType(APPLICATION_M3U8) gen=${gen}`);
      }
      return created.setMediaSource(src);
    }).then((): void => {
      if (gen !== this.playerGeneration) {
        return;
      }
      console.info(`[AudioPlay] setMediaSource 完成 gen=${gen} state=${this.player?.state}`);
      const p: media.AVPlayer | null = this.player;
      if (p !== null) {
        this.prepareAndPlay(p, gen);
      }
    }).catch((raw: ESObject): void => {
      const msg: string = `${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
      if (msg.indexOf('stale player') >= 0 || msg.indexOf('no player') >= 0) {
        return;
      }
      console.error(`[AudioPlay] 播放失败 gen=${gen}: ${msg}`);
      this.errorText = `播放失败：${msg}`;
    });
  }

  private bindPlayerEvents(p: media.AVPlayer, gen: number): void {
    p.on('stateChange', (state: string): void => {
      if (gen !== this.playerGeneration) {
        return;
      }
      if (state !== 'completed') {
        console.info(`[AudioPlay] stateChange gen=${gen} state=${state}`);
        if (state === 'initialized' && !this.prepared) {
          this.prepareAndPlay(p, gen);
        }
        if (state === 'prepared' && !this.playing) {
          this.prepared = true;
          this.duration = p.duration / 1000;
          console.info(`[AudioPlay] stateChange(prepared) gen=${gen} → play()`);
          this.restorePosition();
          p.play();
          this.playing = true;
          console.info(`[AudioPlay] play() 已调用 gen=${gen}`);
        }
        if (state === 'playing') {
          this.applySpeed(p);
          this.applyVolume(p);
        }
        return;
      }
      console.info(`[AudioPlay] completed gen=${gen} → 下一章`);
      this.playing = false;
      this.persistPosition(true);
      this.seconds = 0;
      this.switchChapter(1);
    });
    p.on('timeUpdate', (time: number): void => {
      if (gen !== this.playerGeneration) {
        return;
      }
      this.seconds = time / 1000;
      this.persistPosition(false);
    });
    p.on('durationUpdate', (duration: number): void => {
      if (gen !== this.playerGeneration) {
        return;
      }
      this.duration = duration / 1000;
    });
    p.on('error', (err: ESObject): void => {
      if (gen !== this.playerGeneration) {
        return;
      }
      console.error(`[AudioPlay] player error gen=${gen}: ${err instanceof Error ? (err as Error).message : `${err}`}`);
      this.errorText = `播放器错误：${err instanceof Error ? (err as Error).message : `${err}`}`;
      this.playing = false;
    });
  }

  private applySpeed(p: media.AVPlayer): void {
    try {
      p.setSpeed(this.speed);
    } catch (e) {
      console.warn('[AudioPlay] setSpeed 失败: ' + `${e}`);
    }
  }

  private applyVolume(p: media.AVPlayer): void {
    try {
      p.setVolume(this.volume);
    } catch (e) {
      console.warn('[AudioPlay] setVolume 失败: ' + `${e}`);
    }
  }

  private togglePlay(): void {
    const p: media.AVPlayer | null = this.player;
    if (p === null) {
      return;
    }
    try {
      if (this.playing) {
        p.pause();
        this.playing = false;
        this.persistPosition(true);
      } else {
        p.play();
        this.playing = true;
      }
    } catch (raw) {
      ToastHelper.short(`操作失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    }
  }

  private seekTo(seconds: number): void {
    const p: media.AVPlayer | null = this.player;
    if (p === null) {
      return;
    }
    try {
      p.seek(Math.max(Math.floor(seconds * 1000), 0));
      this.seconds = seconds;
    } catch (e) {
      console.warn('[AudioPlay] seek 失败: ' + `${e}`);
    }
  }

  private skipBy(delta: number): void {
    const target: number = Math.max(0, Math.min(this.duration, this.seconds + delta));
    this.seekTo(target);
  }

  private restorePosition(): void {
    if (this.restored) {
      return;
    }
    this.restored = true;
    const ctx = getContext(this) as common.UIAbilityContext;
    positionOf(ctx, this.bookUrl, this.chapterIndex).then((sec: number): void => {
      if (sec <= 1) {
        return;
      }
      const p: media.AVPlayer | null = this.player;
      const durSec: number = p === null ? 0 : p.duration / 1000;
      if (durSec > 0 && sec >= durSec - 1) {
        return;
      }
      this.seekTo(sec);
      ToastHelper.short(`已从 ${formatClock(sec)} 继续播放`);
    }).catch((): void => {});
  }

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
    savePosition(ctx, this.bookUrl, this.chapterIndex, this.seconds).catch((): void => {});
  }

  private releasePlayer(): void {
    this.playerGeneration++;
    const p: media.AVPlayer | null = this.player;
    this.player = null;
    if (p === null) {
      return;
    }
    try {
      p.off('stateChange');
      p.off('timeUpdate');
      p.off('durationUpdate');
      p.off('error');
    } catch (e) {
      // off 失败不阻塞释放
    }
    p.release().catch((): void => {});
  }

  private async switchChapter(delta: number): Promise<void> {
    const target: number = this.chapterIndex + delta;
    if (target < 0) {
      ToastHelper.short('已经是第一章');
      return;
    }
    if (this.chapterDao === null) {
      return;
    }
    const next: BookChapter | null = await this.chapterDao.getChapterByIndex(this.bookUrl, target);
    if (next === null) {
      ToastHelper.short(delta > 0 ? '已经是最后一章' : '已经是第一章');
      return;
    }
    this.persistPosition(true);
    this.releasePlayer();
    this.chapterIndex = target;
    this.chapterTitle = next.title;
    this.mediaUrl = '';
    this.seconds = 0;
    this.duration = 0;
    this.prepared = false;
    this.playing = false;
    this.restored = false;
    this.lastSavedSecond = -1;
    this.loading = true;
    await this.boot();
  }

  private setSleepTimer(mins: number): void {
    this.cancelSleepTimer();
    this.sleepMinutes = mins;
    this.sleepPanelVisible = false;
    if (mins === 0) {
      this.sleepRemain = 0;
      return;
    }
    this.sleepRemain = mins * 60;
    this.sleepTimer = setInterval((): void => {
      this.sleepRemain -= 1;
      if (this.sleepRemain <= 0) {
        this.cancelSleepTimer();
        this.sleepMinutes = 0;
        const p: media.AVPlayer | null = this.player;
        if (p !== null && this.playing) {
          p.pause();
          this.playing = false;
        }
        ToastHelper.short('定时关闭已到，播放已暂停');
      }
    }, 1000);
  }

  private cancelSleepTimer(): void {
    if (this.sleepTimer >= 0) {
      clearInterval(this.sleepTimer);
      this.sleepTimer = -1;
    }
  }

  private sleepButtonText(): string {
    if (this.sleepMinutes === 0) {
      return '定时';
    }
    if (this.sleepRemain <= 0) {
      return '定时';
    }
    const m: number = Math.floor(this.sleepRemain / 60);
    const s: number = this.sleepRemain % 60;
    return `${m}:${s < 10 ? '0' : ''}${s}`;
  }

  /* ═══════════════════ 视图（对齐朗读页）═══════════════════ */

  private topInsetVp(): number {
    const h: number | undefined = AppStorage.get<number>('statusBarHeightVp');
    return h !== undefined && h > 0 ? h : 0;
  }

  private secondaryTextColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.onSurface, SECONDARY_TEXT_OPACITY);
  }

  private disabledColor(base: number): number {
    return Md3ColorScheme.withAlpha(base, DISABLED_OPACITY);
  }

  private mainButtonLabel(): string {
    return this.playing ? '暂停' : '播放';
  }

  private mainButtonColor(): number {
    return this.playing ? this.colors.primary : this.colors.primaryContainer;
  }

  private mainButtonForeground(): number {
    return this.playing ? this.colors.onPrimary : this.colors.onPrimaryContainer;
  }

  private controlsEnabled(): boolean {
    return this.player !== null && this.prepared && !this.loading && this.errorText.length === 0;
  }

  private coverInitial(): string {
    const text: string = this.bookName.length > 0 ? this.bookName : this.chapterTitle;
    let start: number = 0;
    while (start < text.length) {
      const cp: number = text.charCodeAt(start);
      const isPrefix: boolean = cp === 0x300A || cp === 0x300C || cp === 0x300E
        || cp === 0xFF08 || cp === 0x0028 || cp === 0x3010 || cp === 0x005B
        || cp === 0x0022 || cp === 0x0027 || cp === 0x201C || cp === 0x201D
        || cp <= 0x0020;
      if (!isPrefix) {
        break;
      }
      start++;
    }
    const rest: string = text.substring(start);
    if (rest.length === 0) {
      return '书';
    }
    const first: number = rest.charCodeAt(0);
    if (first >= 0xD800 && first <= 0xDBFF && rest.length > 1) {
      return rest.substring(0, 2);
    }
    return rest.substring(0, 1);
  }

  private bookSubtitle(): string {
    if (this.bookName.length === 0) {
      return this.bookAuthor;
    }
    return this.bookAuthor.length > 0 ? this.bookName + ' · ' + this.bookAuthor : this.bookName;
  }

  private progressText(): string {
    const cur: string = formatClock(this.seconds);
    const total: string = formatClock(this.duration);
    return `${cur} / ${total}`;
  }

  private progressPercent(): number {
    if (this.duration <= 0) {
      return 0;
    }
    return Math.floor(this.seconds / this.duration * 100);
  }

  @Builder
  topBar() {
    Row() {
      Button({ type: ButtonType.Circle }) {
        HIcon({ name: 'chevron_left', iconSize: 22, color: this.colors.onSurface })
      }
      .width(MD3_TOUCH_TARGET_MIN)
      .height(MD3_TOUCH_TARGET_MIN)
      .backgroundColor(Color.Transparent)
      .accessibilityDescription('返回')
      .stateStyles({ pressed: { opacity: 0.6 } })
      .onClick((): void => {
        router.back();
      })

      Text((this.bookName.length > 0 ? this.bookName : '音频书') + ' · ' + (this.playing ? '播放中' : '已暂停'))
        .fontSize(META_FONT_SIZE)
        .fontColor(this.secondaryTextColor())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .height(MD3_TOUCH_TARGET_MIN + 8)
    .padding({ left: 8, right: 8 })
    .margin({ top: this.topInsetVp() })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  coverHero() {
    Column() {
      if (this.coverUrl.length > 0) {
        Image(this.coverUrl)
          .width('56%')
          .aspectRatio(COVER_ASPECT)
          .objectFit(ImageFit.Cover)
          .borderRadius(HMOS_RADIUS_CARD)
          .shadow({ radius: 20, color: Md3ColorScheme.withAlpha(this.colors.scrim, 0.32), offsetX: 0, offsetY: 8 })
      } else {
        Column() {
          Text(this.coverInitial())
            .fontSize(48)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.colors.onPrimaryContainer)
        }
        .width('56%')
        .aspectRatio(COVER_ASPECT)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(this.colors.primaryContainer)
        .borderRadius(HMOS_RADIUS_CARD)
        .shadow({ radius: 20, color: Md3ColorScheme.withAlpha(this.colors.scrim, 0.32), offsetX: 0, offsetY: 8 })
      }
    }
    .width('100%')
    .padding({ top: HMOS_GAP_CARD, bottom: HMOS_GAP_CARD })
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  chapterInfo() {
    Column() {
      Text(this.chapterTitle.length > 0 ? this.chapterTitle : '未命名章节')
        .fontSize(HMOS_FONT_SUBTITLE_L)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onSurface)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Center)
      Text(this.bookSubtitle())
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.secondaryTextColor())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ top: 6 })
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
  }

  @Builder
  speedVolumeSection() {
    Column({ space: 2 }) {
      Row() {
        Text('倍速')
          .fontSize(META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
        Blank()
        ForEach(SPEEDS, (rate: number): void => {
          Text(`${rate}x`)
            .fontSize(META_FONT_SIZE)
            .fontColor(this.speed === rate ? this.colors.onPrimary : this.secondaryTextColor())
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(this.speed === rate ? this.colors.primary : this.colors.surfaceContainerHigh)
            .margin({ left: 4 })
            .onClick((): void => {
              this.speed = rate;
              const p: media.AVPlayer | null = this.player;
              if (p !== null) {
                this.applySpeed(p);
              }
            })
        }, (rate: number): string => `audio-rate-${rate}`)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      AppSlider({
        value: $volume,
        title: '音量',
        min: VOLUME_MIN,
        max: VOLUME_MAX,
        step: VOLUME_STEP,
        showBubble: false,
        suffix: '',
        colors: this.colors,
        onChange: (e: SliderChangeEvent): void => {
          this.volume = e.value;
          const p: media.AVPlayer | null = this.player;
          if (p !== null) {
            this.applyVolume(p);
          }
        },
      })
        .width('100%')
        .margin({ top: 8 })
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
  }

  @Builder
  progressSection() {
    Column() {
      Row() {
        Text(this.progressText())
          .fontSize(META_FONT_SIZE)
          .fontColor(this.colors.onSurface)
        Blank()
        Text(`${this.progressPercent()}` + '%')
          .fontSize(META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
      }
      .width('100%')

      Slider({
        value: this.dragging ? this.seeking : this.seconds,
        min: 0,
        max: this.duration > 0 ? this.duration : 1,
        step: 1,
        style: SliderStyle.OutSet,
      })
        .width('100%')
        .blockColor(this.colors.primary)
        .selectedColor(this.colors.primary)
        .trackColor(this.colors.surfaceContainerHigh)
        .onChange((value: number, mode: SliderChangeMode): void => {
          if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
            this.dragging = true;
            this.seeking = value;
          } else if (mode === SliderChangeMode.End) {
            this.dragging = false;
            this.seekTo(value);
          }
        })
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
  }

  @Builder
  transportButton(icon: string, label: string, isEnabled: boolean, action: () => void) {
    Column({ space: 2 }) {
      HIcon({
        name: icon,
        iconSize: 22,
        color: isEnabled ? this.colors.onSurfaceVariant : this.disabledColor(this.colors.onSurfaceVariant),
      })
      Text(label)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(isEnabled ? this.secondaryTextColor() : this.disabledColor(this.secondaryTextColor()))
        .maxLines(1)
    }
    .width(56)
    .height(MD3_TOUCH_TARGET_MIN + 8)
    .justifyContent(FlexAlign.Center)
    .borderRadius(MD3_RADIUS_MEDIUM)
    .stateStyles({ pressed: { opacity: 0.6 } })
    .accessibilityDescription(label)
    .onClick((): void => {
      if (isEnabled) {
        action();
      }
    })
  }

  @Builder
  transportBar() {
    Row() {
      this.transportButton('skip_previous', '上一章', this.controlsEnabled(), (): void => {
        this.switchChapter(-1);
      })
      this.transportButton('replay_15', '退15秒', this.controlsEnabled(), (): void => {
        this.skipBy(-SKIP_SECONDS);
      })

      Text(this.mainButtonLabel())
        .fontSize(SECTION_FONT_SIZE + 1)
        .fontColor(this.mainButtonForeground())
        .width(CONTROL_BUTTON_MAIN_SIZE)
        .height(CONTROL_BUTTON_MAIN_SIZE)
        .textAlign(TextAlign.Center)
        .borderRadius(CONTROL_BUTTON_MAIN_SIZE / 2)
        .backgroundColor(this.mainButtonColor())
        .stateStyles({ pressed: { opacity: 0.6 } })
        .accessibilityDescription(this.mainButtonLabel())
        .onClick((): void => {
          this.togglePlay();
        })

      this.transportButton('forward_15', '进15秒', this.controlsEnabled(), (): void => {
        this.skipBy(SKIP_SECONDS);
      })
      this.transportButton('skip_next', '下一章', this.controlsEnabled(), (): void => {
        this.switchChapter(1);
      })
    }
    .width('100%')
    .justifyContent(FlexAlign.SpaceBetween)
    .alignItems(VerticalAlign.Center)
    .padding({ left: 4, right: 4 })
  }

  @Builder
  auxBar() {
    Row() {
      Text(this.sleepButtonText())
        .fontSize(META_FONT_SIZE + 1)
        .fontColor(this.sleepMinutes > 0 ? this.colors.primary : this.colors.onSurfaceVariant)
        .height(MD3_TOUCH_TARGET_MIN)
        .padding({ left: 14, right: 14 })
        .textAlign(TextAlign.Center)
        .borderRadius(MD3_RADIUS_MEDIUM)
        .backgroundColor(this.sleepMinutes > 0
          ? Md3ColorScheme.withAlpha(this.colors.primary, 0.12) : this.colors.surfaceContainerHigh)
        .stateStyles({ pressed: { opacity: 0.6 } })
        .accessibilityDescription('定时关闭')
        .onClick((): void => {
          this.sleepPanelVisible = !this.sleepPanelVisible;
        })

      Blank()

      Text('停止')
        .fontSize(META_FONT_SIZE + 1)
        .fontColor(this.colors.onErrorContainer)
        .height(MD3_TOUCH_TARGET_MIN)
        .padding({ left: 12, right: 12 })
        .textAlign(TextAlign.Center)
        .borderRadius(MD3_RADIUS_MEDIUM)
        .backgroundColor(this.colors.errorContainer)
        .stateStyles({ pressed: { opacity: 0.6 } })
        .accessibilityDescription('停止播放')
        .onClick((): void => {
          this.releasePlayer();
          this.playing = false;
          this.prepared = false;
          router.back();
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 4, right: 4 })
  }

  @Builder
  sleepPanel() {
    if (this.sleepPanelVisible) {
      Row() {
        ForEach(SLEEP_OPTIONS, (mins: number): void => {
          Text(mins === 0 ? '关' : `${mins}分`)
            .fontSize(META_FONT_SIZE)
            .fontColor(this.sleepMinutes === mins ? this.colors.onPrimary : this.secondaryTextColor())
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(this.sleepMinutes === mins ? this.colors.primary : this.colors.surfaceContainerHigh)
            .margin({ left: 6 })
            .onClick((): void => {
              this.setSleepTimer(mins);
            })
        }, (mins: number): string => `sleep-${mins}`)
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .margin({ top: 8 })
    }
  }

  @Builder
  readerBody() {
    Scroll() {
      Column({ space: PARAGRAPH_GAP }) {
        this.coverHero()
        this.chapterInfo()
        this.speedVolumeSection()
        this.progressSection()
        this.transportBar()
        this.auxBar()
        this.sleepPanel()
        if (this.mediaUrl.length > 0) {
          Text(this.mediaUrl)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.secondaryTextColor())
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .copyOption(CopyOptions.LocalDevice)
        }
      }
      .width('100%')
      .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 32 })
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
  }

  build() {
    Navigation() {
      Column() {
        this.topBar()
        if (this.loading) {
          LoadingView({
            state: LoadingState.LOADING,
            message: '正在准备播放…',
            detail: '读取章节与音频地址',
            colors: this.colors,
          })
            .layoutWeight(1)
        } else if (this.errorText.length > 0) {
          Column() {
            Text(this.errorText)
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.error)
              .textAlign(TextAlign.Center)
              .width('100%')
            if (this.mediaUrl.length > 0) {
              Button('用浏览器打开')
                .buttonStyle(ButtonStyleMode.NORMAL)
                .height(40)
                .margin({ top: 12 })
                .onClick((): void => {
                  router.pushUrl({
                    url: 'pages/WebViewPage',
                    params: { url: this.mediaUrl, title: this.chapterTitle },
                  }).catch((e: Error): void => {
                    ToastHelper.short(`打开失败：${e.message}`);
                  });
                })
            }
            Button('下一章')
              .buttonStyle(ButtonStyleMode.NORMAL)
              .height(40)
              .margin({ top: 12 })
              .onClick((): void => {
                this.errorText = '';
                this.switchChapter(1);
              })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .padding(HMOS_MARGIN_SIDE)
        } else {
          this.readerBody()
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(true)
    .hideBackButton(true)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
