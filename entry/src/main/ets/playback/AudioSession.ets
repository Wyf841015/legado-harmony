/**
 * 音频书播放会话（全局持有，脱离页面存活）。
 *
 * 为什么需要它：和朗读的 AloudSessionHolder 同理 —— session 原来挂在
 * AudioPlayPage 字段上，页面 aboutToDisappear 就 release()，退出播放页
 * 声音立刻断，浮动条/后台播放无从谈起。
 *
 * 现在 AVPlayer 活在这个单例里，页面只是观察者：进来 attach 绑回调、
 * 离开 detach 换成空回调（不 release）。用户点"停止"或浮动条停止才 release。
 *
 * 浮动条（AudioFloatBar）从这里的静态 get() 拿会话，调 toggle/switchChapter/skipBy。
 */
import media from '@ohos.multimedia.media';
import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { DbProvider } from '../data/db/DbProvider';
import { BookChapterDao } from '../data/dao/BookChapterDao';
import { BookChapter } from '../core/BookChapter';
import { BookSource } from '../core/BookSource';
import { BookSourceRepository } from '../data/repository/BookSourceRepository';
import { BookRepository } from '../data/repository/BookRepository';
import { Book } from '../core/Book';
import { PLAY_MODE_ORDER, PLAY_MODE_RANDOM, PLAY_MODE_SINGLE } from '../core/ReadConfig';
import { HttpClient, HttpRequest, RequestMethod, StrResponse } from '../net/HttpClient';
import { MediaCandidate, extractMediaCandidates, looksLikeMediaUrl } from '../net/MediaUrlExtractor';
import { AudioResolveResult, resolveFromHtml } from '../net/AudioUrlResolver';
import { DEFAULT_SOURCE_UA } from '../rule/engine/SourceContext';
import { CookieStore } from '../net/CookieStore';
import { positionOf, savePosition } from '../viewmodel/VideoPlaybackPrefs';
import { AppPrefs } from '../utils/AppPrefs';
import { image } from '@kit.ImageKit';
import { MediaSessionBridge, MediaSessionHooks, MediaPlaybackState } from './MediaSessionBridge';
import { AudioRefreshResult, refreshAudioUrl } from '../net/AudioUrlRefresher';

const TAG: string = '[AudioSession]';

/**
 * 表示 HLS 的 Content-Type。
 *
 * SDK 的 `media.AVMimeTypes` **只有一个枚举值** `APPLICATION_M3U8` ——
 * 也就是说除 HLS 之外，无法主动告诉 AVPlayer「这是什么容器」，只能靠它自己探测。
 * 所以「是不是 HLS」这件事只能由我们判断，这里列出服务端常见的几种写法。
 */
const HLS_CONTENT_TYPES: string[] = [
  'application/vnd.apple.mpegurl',
  'application/x-mpegurl',
  'application/mpegurl',
  'audio/mpegurl',
  'audio/x-mpegurl',
  'application/hls',
  'x-mpegurl'
];

/** 页面挂上来的观察者回调（页面 @State 靠它更新） */
export interface AudioSessionObserver {
  onStateChange(state: string): void;
  onTimeUpdate(seconds: number): void;
  onDurationUpdate(seconds: number): void;
  onError(message: string): void;
  onLoaded(info: AudioLoadedInfo): void;
}

/** boot 完成后交给页面的元数据（书名/封面/章节） */
export interface AudioLoadedInfo {
  bookName: string;
  bookAuthor: string;
  coverUrl: string;
  chapterTitle: string;
  chapterIndex: number;
  hasMedia: boolean;
  errorText: string;
}

/** 全局单例持有者 */
export class AudioSessionHolder {
  private static current: AudioSession | null = null;

  static get(): AudioSession | null {
    const s: AudioSession | null = AudioSessionHolder.current;
    if (s === null) {
      return null;
    }
    if (s.isReleased()) {
      AudioSessionHolder.current = null;
      return null;
    }
    return s;
  }

  static set(session: AudioSession | null): void {
    AudioSessionHolder.current = session;
  }

  /** 是否有活着的音频会话（朗读页用它做互斥判断） */
  static has(): boolean {
    return AudioSessionHolder.get() !== null;
  }

  static release(): void {
    const s: AudioSession | null = AudioSessionHolder.current;
    AudioSessionHolder.current = null;
    if (s !== null) {
      s.release();
    }
  }

  /** 释放并等实况窗撤干净（互斥切到朗读时必须用这个） */
  static async releaseAsync(): Promise<void> {
    const s: AudioSession | null = AudioSessionHolder.current;
    AudioSessionHolder.current = null;
    if (s !== null) {
      await s.releaseAsync();
    }
  }
}

export class AudioSession {
  private player: media.AVPlayer | null = null;
  private generation: number = 0;
  /**
   * 切章意图序号。
   *
   * switchToChapter 里「取章节」是 await 的（DB 查询），之后才写 chapterIndex
   * 并重建播放器。4 个入口都能并发进来（播放页按钮、浮动条、实况窗 next/prev、
   * 播完自动下一章），连点「下一章」时会有多个 await 同时在飞 ——
   * 若 DB 返回顺序颠倒，先返回的旧意图会覆盖后点的目标，用户听到的是错的章。
   * 每个意图领一个号，await 回来比对即可丢弃被超越的。
   */
  private switchSeq: number = 0;
  /** boot 单飞标志：防止并发 boot 各建一个 AVPlayer（后者覆盖前者且不释放） */
  private booting: boolean = false;
  private observer: AudioSessionObserver | null = null;
  /** 观察者绑定令牌（自增）：detach 时用它核对自己还是不是当前绑定者 */
  private attachToken: number = 0;
  private released: boolean = false;
  private context: common.Context | null = null;
  /** 实况窗（AVSession + 长时任务），与朗读页同一套 */
  private mediaSession: MediaSessionBridge = MediaSessionBridge.shared();
  private lastMediaChapter: string = '';
  private lastMediaBook: string = '';
  private lastMediaCover: string = '';

  private bookUrl: string = '';
  private chapterIndex: number = 0;
  private chapterTitle: string = '';
  private mediaUrl: string = '';
  private requestHeaders: Map<string, string> = new Map<string, string>();
  private chapterDao: BookChapterDao | null = null;
  /** 当前书源 + 目录接口地址，供签名过期时重解析（boot 填入） */
  private currentSource: BookSource | null = null;
  private tocBaseUrl: string = '';
  /** 本会话是否已为当前章做过一次「签名过期重解析」，防止失败无限重试 */
  private urlRefreshed: boolean = false;
  private restored: boolean = false;
  private lastSavedSecond: number = -1;
  private lastSaveAt: number = 0;

  private _playing: boolean = false;
  /**
   * 用户是否希望播放（意图），与 `_playing`（引擎实际状态）**分开**。
   *
   * 原来只用一个 `_playing` 同时承担两种语义，导致：起播前（player 还是
   * idle/initialized）按播放 → play() 被引擎 reject，`_playing` 却被乐观置 true，
   * 等 stateChange('prepared') 到来时「!this._playing」不成立 → 再也不自动播。
   * 用户看到图标从播放切成暂停，但一点声音都没有。
   */
  private wantPlay: boolean = true;
  prepared: boolean = false;
  seconds: number = 0;
  duration: number = 0;
  speed: number = 1;
  volume: number = 1;
  /** 单本书播放模式（ReadConfig.playMode；默认顺序） */
  private playMode: number = PLAY_MODE_ORDER;
  /** 单本书有声增益（ReadConfig.audioGain；<0 表示跟随全局/无增益） */
  private audioGain: number = -1;

  constructor(bookUrl: string, chapterIndex: number, chapterTitle: string, context: common.Context) {
    this.bookUrl = bookUrl;
    this.chapterIndex = chapterIndex;
    this.chapterTitle = chapterTitle;
    this.context = context;
  }

  /**
   * 页面进来绑观察者，返回本次绑定的令牌。
   *
   * 只有一个槽位：浮动条能 push 出第二个播放页实例，后建的会顶掉前一个的
   * 观察者。返回令牌让页面 detach 时能核对"现在绑的还是不是我"。
   */
  attach(observer: AudioSessionObserver): number {
    this.attachToken++;
    this.observer = observer;
    return this.attachToken;
  }

  /**
   * 页面离开解绑（不 release，声音继续）。
   *
   * 带令牌核对：以前无条件置空，后建页面退出时会顺带清掉前一个页面的观察者，
   * 而前一个页面的 onPageShow 不会重新 attach —— 那一页的进度/状态永久冻结
   * （按钮还能点，但时间不动）。
   */
  detach(token: number = -1): void {
    if (token >= 0 && token !== this.attachToken) {
      return;
    }
    this.observer = null;
    this.attachToken = 0;
  }

  isReleased(): boolean {
    return this.released;
  }

  isPlaying(): boolean {
    return this._playing;
  }

  getBookUrl(): string {
    return this.bookUrl;
  }

  getChapterTitle(): string {
    return this.chapterTitle;
  }

  getChapterIndex(): number {
    return this.chapterIndex;
  }

  /** 浮层/外部触发的播放暂停 */
  async toggle(): Promise<void> {
    const p: media.AVPlayer | null = this.player;
    if (this._playing) {
      this.wantPlay = false;
      if (p === null) {
        this.notifyState('paused');
        return;
      }
      await this.doPause(p);
      return;
    }
    this.wantPlay = true;
    if (p === null) {
      // 还在 boot 中（player 未建）→ 只记意图，prepared 后会自动播
      this.notifyState('paused');
      return;
    }
    const state: string = p.state;
    if (state === 'prepared' || state === 'paused' || state === 'completed') {
      await this.doPlay(p);
      return;
    }
    // idle / initialized：引擎还没准备好，此时 play() 必被 reject（5400102）。
    // 只记意图交给 stateChange('prepared') 那一支，别乐观翻 _playing。
    console.info(`${TAG} toggle: player 状态=${state}，播放意图已记下`);
    this.notifyState('paused');
  }

  /**
   * 播（异步接口必须 await + catch）。
   *
   * AVPlayer 的 play/pause/seek/setSpeed 在 API 26 都是返回 Promise 的，
   * 状态非法时以 **reject** 失败 —— 同步 try/catch 接不住，只会变成
   * unhandled rejection，日志里看不出是哪一行。
   */
  private async doPlay(p: media.AVPlayer): Promise<void> {
    try {
      await p.play();
      this._playing = true;
      this.wantPlay = true;
      this.notifyState('playing');
    } catch (e) {
      this._playing = false;
      console.warn(`${TAG} play 失败: ${e}`);
      this.notifyState('paused');
    }
  }

  private async doPause(p: media.AVPlayer): Promise<void> {
    try {
      await p.pause();
      this._playing = false;
      this.persistPosition(true);
      this.notifyState('paused');
    } catch (e) {
      // 暂停失败时引擎其实还在播 → 把真实状态读回来，别让 UI 与声音脱节
      this._playing = p.state === 'playing';
      console.warn(`${TAG} pause 失败: ${e}`);
      this.notifyState(this._playing ? 'playing' : 'paused');
    }
  }

  /** 浮层/外部触发的切章（相对） */
  async switchChapter(delta: number): Promise<void> {
    if (delta > 0 && this.playMode === PLAY_MODE_RANDOM && this.chapterDao !== null) {
      const total: number = await this.chapterDao.getChapterCount(this.bookUrl);
      if (total > 1) {
        let target: number = this.chapterIndex;
        for (let i = 0; i < 8 && target === this.chapterIndex; i++) {
          target = Math.floor(Math.random() * total);
        }
        if (target !== this.chapterIndex) {
          await this.switchToChapter(target);
          return;
        }
      }
    }
    await this.switchToChapter(this.chapterIndex + delta);
  }

  /** 本章播完后的自动下一章：单章循环 / 随机 / 顺序 */
  private async advanceOnCompleted(): Promise<void> {
    if (this.playMode === PLAY_MODE_SINGLE) {
      await this.switchToChapter(this.chapterIndex);
      return;
    }
    await this.switchChapter(1);
  }

  /** 跳到指定章节下标（目录/书签点章用） */
  async switchToChapter(target: number): Promise<void> {
    if (target < 0 || this.chapterDao === null) {
      return;
    }
    const seq: number = ++this.switchSeq;
    const next: BookChapter | null = await this.chapterDao.getChapterByIndex(this.bookUrl, target);
    // 期间已有更晚的切章意图（连点下一章 / 实况窗按键）→ 本次作废，
    // 否则会把用户最后想听的那一章覆盖掉。
    if (seq !== this.switchSeq || this.released) {
      return;
    }
    if (next === null) {
      return;
    }
    this.persistPosition(true);
    this.releasePlayer();
    this.chapterIndex = target;
    this.chapterTitle = next.title;
    // 切章立即落盘当前章（persistPosition 在 seconds=0 时会跳过）
    if (this.context !== null) {
      AppPrefs.setNumber(this.context, 'audioLastChapter_' + this.bookUrl, target).catch((): void => {});
    }
    // 切章即落库：书架「最近阅读」排序读 books.durChapterTime，音频以前只写
    // AppPrefs，库里恒为 0。此处 seconds 已归零，必须单独补一次（pos=0）。
    this.persistShelfProgress();
    this.mediaUrl = '';
    this.seconds = 0;
    this.duration = 0;
    this.prepared = false;
    this._playing = false;
    this.restored = false;
    await this.boot();
  }

  /** 浮层/外部触发的 ±秒 */
  skipBy(delta: number): void {
    const p: media.AVPlayer | null = this.player;
    if (p === null) {
      return;
    }
    // duration 还是 0（尚未 prepared / 流式源没给时长）时不能 seek：
    // Math.min(0, x) 会得到 0，等于把进度打回开头。
    if (this.duration <= 0) {
      console.info(`${TAG} skipBy 跳过：duration 未知`);
      return;
    }
    const target: number = Math.max(0, Math.min(this.duration, this.seconds + delta));
    const prev: number = this.seconds;
    this.seconds = target;
    this.notifyTime(target);
    // 注：ArkTS 里 AVPlayer.seek/setSpeed/setVolume 是**同步 void**
    // （只有 play/pause 返回 Promise），所以这里用 try/catch 而不是 .catch。
    try {
      p.seek(Math.floor(target * 1000));
    } catch (e) {
      // seek 失败：把进度回滚，否则进度条会停在没生效的位置然后被 timeUpdate 拽回去
      this.seconds = prev;
      this.notifyTime(prev);
      console.warn(`${TAG} skipBy seek 失败: ${e}`);
    }
  }

  seekTo(seconds: number): void {
    const p: media.AVPlayer | null = this.player;
    if (p === null) {
      return;
    }
    const prev: number = this.seconds;
    this.seconds = seconds;
    try {
      p.seek(Math.max(Math.floor(seconds * 1000), 0));
    } catch (e) {
      this.seconds = prev;
      console.warn(`${TAG} seekTo 失败: ${e}`);
    }
  }

  setSpeed(speed: number): void {
    this.speed = speed;
    const p: media.AVPlayer | null = this.player;
    if (p !== null) {
      try {
        p.setSpeed(speed);
      } catch (e) {
        console.warn(`${TAG} setSpeed 失败: ${e}`);
      }
    }
  }

  /** 实际输出音量：用户音量 × 本书有声增益（0..100 → 0%..100% 提升，上限 1.0） */
  private effectiveVolume(): number {
    const factor: number = this.audioGain >= 0 ? 1 + this.audioGain / 100 : 1;
    return Math.max(0, Math.min(1, this.volume * factor));
  }

  setVolume(volume: number): void {
    this.volume = volume;
    const p: media.AVPlayer | null = this.player;
    if (p !== null) {
      try {
        p.setVolume(this.effectiveVolume());
      } catch (e) {
        console.warn(`${TAG} setVolume 失败: ${e}`);
      }
    }
  }

  /** 页面进来：若已有会话在播，绑观察者并把当前状态推给页面；否则 boot */
  async start(observer: AudioSessionObserver): Promise<void> {
    this.attach(observer);
    if (this.player === null && this.mediaUrl.length === 0) {
      await this.boot();
    } else {
      // 已有会话：把当前状态推给新页面
      this.notifyState(this._playing ? 'playing' : 'paused');
      this.notifyTime(this.seconds);
      this.notifyDuration(this.duration);
      this.pushLoadedInfo(true);
    }
  }

  async boot(): Promise<void> {
    if (this.bookUrl.length === 0) {
      this.pushLoadedInfo(false, '缺少书籍参数');
      return;
    }
    // 单飞：boot 里有 6+ 次 await（DB / 书源 / HTTP 解析）。并发进来时
    // 后一次会把 this.player 覆盖成新实例，前一个既不 release 也不 off，
    // 白跑一轮网络且泄漏一个 AVPlayer。后来者直接放弃，交给先到的那次。
    if (this.booting) {
      console.info(`${TAG} boot 已在进行中，跳过重复调用`);
      return;
    }
    this.booting = true;
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      this.chapterDao = new BookChapterDao(store);
      const chapter: BookChapter | null =
        await this.chapterDao.getChapterByIndex(this.bookUrl, this.chapterIndex);
      if (chapter === null) {
        this.pushLoadedInfo(false, '章节不存在');
        return;
      }
      if (this.chapterTitle.length === 0) {
        this.chapterTitle = chapter.title;
      }
      let book: Book | null = null;
      let source: BookSource | null = null;
      try {
        book = await BookRepository.fromProvider().getBook(this.bookUrl);
        if (book !== null) {
          this.loadedBookName = book.name;
          this.loadedBookAuthor = book.author;
          this.loadedCoverUrl = book.customCoverUrl.length > 0 ? book.customCoverUrl : book.coverUrl;
          // 单本书阅读设置：播放模式 / 有声增益
          const cfg = book.readConfigObj();
          this.playMode = cfg.playMode >= 0 ? cfg.playMode : PLAY_MODE_ORDER;
          this.audioGain = cfg.audioGain;
          // 封面异步晚到时重推元数据（state 可能已经 playing 过了）
          this.syncMedia().catch((): void => {});
          const origin: string = book.origin;
          if (origin.length > 0) {
            source = await BookSourceRepository.fromProvider().getSource(origin);
          }
        }
      } catch (e) {
        source = null;
      }
      const url: string = chapter.url.length > 0 ? chapter.url : chapter.baseUrl;
      if (url.length === 0) {
        this.pushLoadedInfo(false, '这一章没有音频地址');
        return;
      }
      // 记住书源与目录接口地址：媒体直链签名过期后可据此重解析出新链接
      this.currentSource = source;
      this.tocBaseUrl = chapter.baseUrl;
      this.urlRefreshed = false;
      this.requestHeaders = this.buildHeaders(source, url);
      console.info(`${TAG} boot url=${url} source=${source === null ? 'null' : source.getKey()} headers=${this.requestHeaders.size}`);

      if (looksLikeMediaUrl(url)) {
        console.info(`${TAG} 快速路径：媒体直链`);
        this.mediaUrl = url;
        this.pushLoadedInfo(true);
        this.startPlayback();
        return;
      }
      const page: StrResponse = await this.fetchChapterPage(url);
      if (!page.ok || page.body.length === 0) {
        this.pushLoadedInfo(false, '播放页请求失败，可用浏览器打开试试');
        return;
      }
      let playUrl: string = '';
      if (source !== null && source.ruleContent.content.trim().length > 0) {
        const resolved: AudioResolveResult = resolveFromHtml(page.body, url, source, chapter, book);
        playUrl = resolved.playUrl;
      }
      if (playUrl.length === 0) {
        const list: MediaCandidate[] = extractMediaCandidates(page.body, url);
        playUrl = list.length > 0 ? list[0].url : '';
      }
      if (playUrl.length === 0) {
        this.pushLoadedInfo(false, '没找到音频地址（可用浏览器打开试试）');
        return;
      }
      console.info(`${TAG} 起播 playUrl=${playUrl.substring(0, 160)}`);
      this.mediaUrl = playUrl;
      this.pushLoadedInfo(true);
      this.startPlayback();
    } catch (raw) {
      this.pushLoadedInfo(false, `加载失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    } finally {
      // 必须在所有出口释放单飞标志：boot 内有多处提前 return（章节不存在、
      // 没有音频地址…），漏了任何一条都会让后续切章/重试永远被跳过。
      this.booting = false;
    }
  }

  private pushLoadedInfo(hasMedia: boolean, errorText: string = ''): void {
    const info: AudioLoadedInfo = {
      bookName: this.loadedBookName,
      bookAuthor: this.loadedBookAuthor,
      coverUrl: this.loadedCoverUrl,
      chapterTitle: this.chapterTitle,
      chapterIndex: this.chapterIndex,
      hasMedia: hasMedia,
      errorText: errorText,
    };
    const obs: AudioSessionObserver | null = this.observer;
    if (obs !== null) {
      obs.onLoaded(info);
    }
  }

  private loadedBookName: string = '';
  private loadedBookAuthor: string = '';
  private loadedCoverUrl: string = '';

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
        // ignore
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

  /** 实况窗：播控回调全部指向全局会话（页面销毁后仍有效） */
  private async setupMediaSession(): Promise<void> {
    if (this.mediaSession.isActive() || this.context === null) {
      return;
    }
    const hooks: MediaSessionHooks = new MediaSessionHooks();
    hooks.onPlay = (): void => {
      const s: AudioSession | null = AudioSessionHolder.get();
      if (s !== null && !s.isPlaying()) {
        s.toggle();
      }
    };
    hooks.onPause = (): void => {
      const s: AudioSession | null = AudioSessionHolder.get();
      if (s !== null && s.isPlaying()) {
        s.toggle();
      }
    };
    hooks.onStop = (): void => {
      AudioSessionHolder.release();
    };
    hooks.onNext = (): void => {
      const s: AudioSession | null = AudioSessionHolder.get();
      if (s !== null) {
        s.switchChapter(1).catch((): void => {});
      }
    };
    hooks.onPrevious = (): void => {
      const s: AudioSession | null = AudioSessionHolder.get();
      if (s !== null) {
        s.switchChapter(-1).catch((): void => {});
      }
    };
    hooks.onFastForward = (seconds: number): void => {
      const s: AudioSession | null = AudioSessionHolder.get();
      if (s !== null) {
        s.skipBy(seconds > 0 ? seconds : 15);
      }
    };
    hooks.onRewind = (seconds: number): void => {
      const s: AudioSession | null = AudioSessionHolder.get();
      if (s !== null) {
        s.skipBy(-(seconds > 0 ? seconds : 15));
      }
    };
    const ok: boolean = await this.mediaSession.start(this.context as common.UIAbilityContext, hooks,
      MediaSessionBridge.TAG_AUDIO);
    if (!ok) {
      console.warn(`${TAG} 实况窗建立失败: ${this.mediaSession.lastError()}`);
      return;
    }
    // 新建的 AVSession 没有元数据：清掉去重标记，否则 syncMedia 判定「没变化」
    // 跳过推送，实况窗就是一格空白（互斥切换后被 destroy 重建时最容易撞上）。
    this.lastMediaChapter = '';
    this.lastMediaBook = '';
    this.lastMediaCover = '';
    await this.syncMedia();
  }

  /** 推元数据/播放态到实况窗（章名或状态变化才推，避免刷屏） */
  private async syncMedia(): Promise<void> {
    if (!this.mediaSession.isActive()) {
      return;
    }
    const book: string = this.loadedBookName.length > 0 ? this.loadedBookName : this.bookUrl;
    if (this.chapterTitle.length > 0 &&
      (this.chapterTitle !== this.lastMediaChapter || book !== this.lastMediaBook
        || this.loadedCoverUrl !== this.lastMediaCover)) {
      this.lastMediaChapter = this.chapterTitle;
      this.lastMediaBook = book;
      this.lastMediaCover = this.loadedCoverUrl;
      const cover: image.PixelMap | null = await this.mediaSession.loadCover(this.loadedCoverUrl);
      await this.mediaSession.setMetadata(this.bookUrl, book, this.chapterTitle, cover,
        Math.floor(this.duration * 1000));
    }
    const state: MediaPlaybackState = this._playing ? MediaPlaybackState.PLAYING : MediaPlaybackState.PAUSED;
    await this.mediaSession.setState(state, Math.floor(this.seconds * 1000), this.speed);
  }

  /** 按 Content-Type 判断是否 HLS */
  private static isHlsContentType(contentType: string): boolean {
    const lower: string = contentType.toLowerCase();
    for (let i: number = 0; i < HLS_CONTENT_TYPES.length; i++) {
      if (lower.indexOf(HLS_CONTENT_TYPES[i]) >= 0) {
        return true;
      }
    }
    return false;
  }

  /**
   * 起播前探测 Content-Type（只看响应头，不读 body）。
   *
   * ## 为什么必须有这一步
   *
   * `createMediaSourceWithUrl` 之后能不能播，取决于 AVPlayer 能否自己识别容器；
   * 而 `AVMimeTypes` 只提供 `APPLICATION_M3U8` 一个值 —— 除 HLS 外我们无法主动声明格式。
   * 当地址是**动态接口**（`/api/media?id=123` 这种路径末段没有扩展名）时：
   *
   * - 实际是 HLS → AVPlayer 探测失败，抛
   *   `Unsupported Format: CONTAINER_ERR-unsupport interface, unsupport
   *    container format type, null-`，用户完全看不懂
   * - 实际是网页 → 同一条错，但真实原因是「拿到的是 HTML（登录页/错误页）」
   *
   * 先 HEAD 一眼就能把这两种分开：HLS 补 `setMimeType`，HTML 直接给可读提示。
   *
   * ## 降级
   *
   * HEAD 被 CDN 拒（405/403）或超时 → 返回空串，调用方按原样尝试。
   * 绝不能因为「探测失败」就不播。
   */
  private async probeContentType(url: string): Promise<string> {
    try {
      const req: HttpRequest = new HttpRequest(url);
      req.method = RequestMethod.HEAD;
      req.setTimeout(4000, 6000);
      req.setUseCookie(true);
      this.requestHeaders.forEach((value: string, key: string): void => {
        req.headers.set(key, value);
      });
      const resp: StrResponse = await HttpClient.request(req);
      if (!resp.ok) {
        return '';
      }
      const contentType: string = HttpClient.headerOf(resp.headers, 'content-type');
      console.info(`${TAG} 探测 contentType=${contentType} final=${resp.finalUrl.substring(0, 140)}`);
      return contentType;
    } catch (e) {
      console.info(`${TAG} 探测失败（不阻断起播）: ${e}`);
      return '';
    }
  }

  /**
   * 媒体直链签名过期后，重新解析出最新直链并重播一次。
   *
   * 触发条件（见 handlePlayError）：当前地址是媒体直链、错误像容器/403、
   * 且本会话本章还没重试过。重解析用 chapter.baseUrl（目录接口）拿新签名。
   * 失败就保持原错误不变 —— 这是尽力而为的兜底，不能掩盖真实问题。
   */
  private retryWithFreshUrl(gen: number): void {
    if (this.urlRefreshed || gen !== this.generation || this.released) {
      return;
    }
    this.urlRefreshed = true;
    refreshAudioUrl(this.currentSource, this.tocBaseUrl, this.loadedBookName,
      this.loadedBookAuthor, this.bookUrl, this.chapterIndex, this.chapterTitle,
      this.requestHeaders).then((result: AudioRefreshResult): void => {
      if (gen !== this.generation || this.released) {
        return;
      }
      if (result.url.length === 0) {
        console.info(`${TAG} 签名重解析未成功：${result.reason}`);
        const obs0: AudioSessionObserver | null = this.observer;
        if (obs0 !== null) {
          obs0.onError('这个音频地址已失效，且无法自动刷新。可到目录页刷新目录后重试。');
        }
        return;
      }
      if (result.url === this.mediaUrl) {
        console.info(`${TAG} 签名重解析拿到相同地址，跳过重播`);
        const obs1: AudioSessionObserver | null = this.observer;
        if (obs1 !== null) {
          obs1.onError('这个音频地址已失效（刷新目录后仍未更新），请到目录页刷新重试。');
        }
        return;
      }
      console.info(`${TAG} 签名已过期，换新直链重播`);
      this.mediaUrl = result.url;
      this.pushLoadedInfo(true);
      this.startPlayback();
    });
  }

  /** 判断是否是「签名过期/容器不支持」这类值得重解析的错误 */
  private static isExpiredLinkError(msg: string): boolean {
    const lower: string = msg.toLowerCase();
    return lower.indexOf('container_err') >= 0 || lower.indexOf('unsupported format') >= 0 ||
      lower.indexOf('403') >= 0 || lower.indexOf('source error') >= 0;
  }

  private startPlayback(): void {
    const gen: number = ++this.generation;
    console.info(`${TAG} startPlayback gen=${gen} url=${this.mediaUrl.substring(0, 140)}`);
    // 路径末段本身带媒体扩展名（.m3u8 / .mp3 / .m4a …）：URL 已说明格式，
    // 不必再花一次往返，直接建 player。
    if (looksLikeMediaUrl(this.mediaUrl)) {
      this.createPlayer(gen);
      return;
    }
    // 动态接口：先探一眼，否则 AVPlayer 只会吐 CONTAINER_ERR 错误码
    this.probeContentType(this.mediaUrl).then((contentType: string): void => {
      if (gen !== this.generation || this.released) {
        return;
      }
      if (contentType.indexOf('text/html') >= 0) {
        // 拿到的是网页不是音频：给出可操作提示，别抛 AV 错误码
        this.pushLoadedInfo(false,
          '这个地址返回的是网页不是音频（可能需要 Cookie，或该源已失效）。可用浏览器打开同一地址确认。');
        return;
      }
      this.detectedContentType = contentType;
      this.createPlayer(gen);
    }).catch((raw: ESObject): void => {
      if (gen !== this.generation || this.released) {
        return;
      }
      console.info(`${TAG} 探测异常，按原样尝试: ${raw}`);
      this.createPlayer(gen);
    });
  }

  /** 最近一次探测到的 Content-Type（决定是否补 setMimeType） */
  private detectedContentType: string = '';

  private createPlayer(gen: number): void {
    const headers: Record<string, string> = {};
    this.requestHeaders.forEach((value: string, key: string): void => {
      headers[key] = value;
    });
    media.createAVPlayer().then((created: media.AVPlayer): Promise<void> => {
      if (gen !== this.generation || this.released) {
        created.release().catch((): void => {});
        return Promise.reject(new Error('stale player'));
      }
      // 覆盖前先收掉可能残留的旧实例：并发路径下（boot 与切章交错）
      // 上一路可能已经把 player 建好，直接覆盖会让它既不 release 也不 off，
      // 泄漏 native AVPlayer（音频解码器）直到进程退出。
      this.releasePlayerQuiet();
      this.player = created;
      this.bindPlayerEvents(created, gen);
      const src: media.MediaSource = media.createMediaSourceWithUrl(this.mediaUrl, headers);
      // 两路判定并集：URL 里出现 m3u8（含 query 参数里的），
      // 或探测到的 Content-Type 是 HLS。之前只判 URL 字面，
      // 动态接口返回 HLS 时永远补不上 MIME → AVPlayer 抛 CONTAINER_ERR。
      if (this.mediaUrl.toLowerCase().indexOf('.m3u8') >= 0
        || AudioSession.isHlsContentType(this.detectedContentType)) {
        src.setMimeType(media.AVMimeTypes.APPLICATION_M3U8);
      }
      return created.setMediaSource(src);
    }).then((): void => {
      if (gen !== this.generation) {
        return;
      }
      const p: media.AVPlayer | null = this.player;
      if (p !== null) {
        this.prepareAndPlay(p, gen);
      }
    }).catch((raw: ESObject): void => {
      const msg: string = `${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
      if (msg.indexOf('stale player') >= 0) {
        return;
      }
      console.error(`${TAG} 播放失败 gen=${gen}: ${msg}`);
      if (looksLikeMediaUrl(this.mediaUrl) && AudioSession.isExpiredLinkError(msg)) {
        console.info(`${TAG} 疑似签名过期（建会话），尝试重解析重播`);
        this.retryWithFreshUrl(gen);
        return;
      }
      const obs: AudioSessionObserver | null = this.observer;
      if (obs !== null) {
        obs.onError(msg);
      }
    });
  }

  private prepareAndPlay(p: media.AVPlayer, gen: number): void {
    if (gen !== this.generation) {
      return;
    }
    const state: string = p.state;
    if (state === 'idle') {
      return; // 等 stateChange(initialized)
    }
    if (state !== 'initialized' && state !== 'stopped') {
      return;
    }
    p.prepare().then((): void => {
      // prepare().then 早于状态机到 prepared，play 交给 stateChange
    }).catch((raw: ESObject): void => {
      console.error(`${TAG} prepare 失败: ${raw}`);
    });
  }

  private bindPlayerEvents(p: media.AVPlayer, gen: number): void {
    p.on('stateChange', (state: string): void => {
      if (gen !== this.generation) {
        return;
      }
      this.notifyState(state);
      if (state === 'initialized' && !this.prepared) {
        this.prepareAndPlay(p, gen);
      }
      if (state === 'prepared' && !this._playing) {
        this.prepared = true;
        this.duration = p.duration / 1000;
        this.notifyDuration(this.duration);
        this.restorePosition();
        // 只有用户仍希望播放才自动起播：起播前按过暂停（wantPlay=false）时
        // 不该又自己响起来。
        if (this.wantPlay) {
          void this.doPlay(p);
        } else {
          this.notifyState('paused');
        }
      }
      if (state === 'playing') {
        try {
          p.setSpeed(this.speed);
        } catch (e) {
          console.warn(`${TAG} 播放态 setSpeed 失败: ${e}`);
        }
        try {
          p.setVolume(this.effectiveVolume());
        } catch (e) {
          console.warn(`${TAG} 播放态 setVolume 失败: ${e}`);
        }
        // 实况窗失败不该影响播放本身，但必须有人接住 rejection：
        // 裸调 async 方法只会变成 unhandled rejection，日志里看不出是哪一条。
        this.setupMediaSession().catch((): void => {});
        this.syncMedia().catch((): void => {});
      }
      if (state === 'paused') {
        this.persistPosition(true); // 暂停也存进度
        this.syncMedia().catch((): void => {});
      }
      if (state === 'completed') {
        this._playing = false;
        this.persistPosition(true);
        this.seconds = 0;
        this.advanceOnCompleted().catch((raw: ESObject): void => {
          // 自动下一章失败（DB 异常等）必须留痕，否则表现为「播完就停了」且无提示
          console.warn(`${TAG} 播完自动下一章失败: ${raw}`);
        });
      }
    });
    p.on('timeUpdate', (time: number): void => {
      if (gen !== this.generation) {
        return;
      }
      this.seconds = time / 1000;
      this.notifyTime(this.seconds);
      this.persistPosition(false);
    });
    p.on('durationUpdate', (duration: number): void => {
      if (gen !== this.generation) {
        return;
      }
      this.duration = duration / 1000;
      this.notifyDuration(this.duration);
    });
    p.on('error', (err: ESObject): void => {
      if (gen !== this.generation) {
        return;
      }
      const msg: string = err instanceof Error ? (err as Error).message : `${err}`;
      console.error(`${TAG} player error: ${msg}`);
      this._playing = false;
      // 媒体直链 + 容器/403 类错误：多半是缓存的签名过期，重解析后再播一次。
      // 重解析成功会自己 startPlayback；失败则照常把错误抛给页面。
      if (looksLikeMediaUrl(this.mediaUrl) && AudioSession.isExpiredLinkError(msg)) {
        console.info(`${TAG} 疑似签名过期，尝试重解析重播`);
        this.retryWithFreshUrl(gen);
        return;
      }
      const obs: AudioSessionObserver | null = this.observer;
      if (obs !== null) {
        obs.onError(msg);
      }
    });
  }

  private notifyState(state: string): void {
    const obs: AudioSessionObserver | null = this.observer;
    if (obs !== null) {
      obs.onStateChange(state);
    }
  }

  private notifyTime(seconds: number): void {
    const obs: AudioSessionObserver | null = this.observer;
    if (obs !== null) {
      obs.onTimeUpdate(seconds);
    }
  }

  private notifyDuration(seconds: number): void {
    const obs: AudioSessionObserver | null = this.observer;
    if (obs !== null) {
      obs.onDurationUpdate(seconds);
    }
  }

  private restorePosition(): void {
    if (this.restored) {
      return;
    }
    this.restored = true;
    const ctx: common.Context | null = this.context;
    if (ctx === null) {
      return;
    }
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
    }).catch((): void => {});
  }

  /**
   * 把播放位置写回 books 表，供书架「最近阅读 / 最新或阅读」排序使用。
   *
   * 音频的续听章节一直存在 AppPrefs（audioLastChapter_），但书架排序读的是
   * books.durChapterTime —— 文本/漫画每次翻页都会写它，音频以前完全不写，
   * 导致播过的音频书 durChapterTime 恒为 0，永远排在书架最后。
   *
   * 复用 updateVideoPlayProgress：一次写全 durChapterIndex / durChapterPos /
   * durChapterTitle / durChapterTime 并清零 lastCheckCount，与阅读进度同口径。
   * 这是高频写入（5 秒节流 + 切章/暂停/退出），绝不广播 DataChangeBus，
   * 否则全应用观察者会被每 5 秒唤起来查库。
   */
  private persistShelfProgress(): void {
    if (this.bookUrl.length === 0) {
      return;
    }
    try {
      const repo: BookRepository = BookRepository.fromProvider();
      const now: number = Date.now();
      repo.updateVideoPlayProgress(this.bookUrl, this.chapterIndex, Math.floor(this.seconds),
        this.chapterTitle, now).catch((e: Error): void => {
        console.warn(`${TAG} 书架进度落库失败: ${e.message}`);
      });
    } catch (e) {
      console.warn(`${TAG} 书架进度落库失败: ${e}`);
    }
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
    const ctx: common.Context | null = this.context;
    if (ctx !== null) {
      savePosition(ctx, this.bookUrl, this.chapterIndex, this.seconds).catch((): void => {});
    }
    // 记住"这本书最后听到第几章"——下次进播放页从这章续，而不是第一章。
    // 用 AppPrefs（落盘）而非 AppStorage（进程重启即丢）。
    if (ctx !== null) {
      AppPrefs.setNumber(ctx, 'audioLastChapter_' + this.bookUrl, this.chapterIndex).catch((): void => {});
    }
    // 续听章节在 AppPrefs，但书架排序读 books.durChapterTime —— 同步落库。
    this.persistShelfProgress();
    this.syncMedia().catch((): void => {});
  }

  private releasePlayer(): void {
    this.generation++;
    this.releasePlayerQuiet();
  }

  /**
   * 释放当前 player，但**不推进 generation**。
   *
   * 给 startPlayback 在覆盖 this.player 之前清场用：那里刚拿到自己的 gen，
   * 若调 releasePlayer 会把 gen 自增，导致这次 startPlayback 立刻变成过期的一路。
   */
  private releasePlayerQuiet(): void {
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
      // ignore
    }
    p.release().catch((): void => {});
  }

  /** 用户点停止：彻底释放 */
  release(): void {
    // 幂等：hooks.onStop、浮动条关闭、页面停止三处都可能触发，
    // 重复进来会重复 destroy + 重复落盘（日志噪音，destroy 里还会打 errorText）
    if (this.released) {
      return;
    }
    this.released = true;
    this.wantPlay = false;
    // 存最后一笔进度（退出/停止都要留痕）
    this.persistPosition(true);
    this.releasePlayer();
    this.observer = null;
    this.mediaSession.destroy(MediaSessionBridge.TAG_AUDIO).catch((): void => {});
  }

  /**
   * 释放并**等到实况窗真的撤掉**。
   *
   * 互斥切换必须用这个：朗读页要等音频的 AVSession 销毁完再建自己的，
   * 否则「new start → 老 destroy 完成」会把刚建好的会话置空，实况窗直接消失。
   */
  async releaseAsync(): Promise<void> {
    if (this.released) {
      return;
    }
    this.released = true;
    this.wantPlay = false;
    this.persistPosition(true);
    this.releasePlayer();
    this.observer = null;
    try {
      await this.mediaSession.destroy(MediaSessionBridge.TAG_AUDIO);
    } catch (e) {
      // 销毁失败不影响播放器已停
    }
  }
}
