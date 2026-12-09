/**
 * 朗读的媒体会话桥（@kit.AVSessionKit）。
 *
 * 为什么朗读要接 AVSession：
 *   · 只有接了会话，锁屏 / 通知中心 / 耳机线控 / 车机才会出现播控卡片并回调本应用；
 *   · 系统按「有活跃音频会话」判断应用是否该在后台继续跑 —— 光在 module.json5 里
 *     声明 audioPlayback 不够，切后台仍会被挂起（真机表现：锁屏后朗读停住）。
 *
 * 设计取舍：
 *   1. 本类只做「系统 ↔ 页面」的搬运，不持有播放逻辑：页面把四个播控回调传进来，
 *      会话把命令原样回抛，避免在这里再写一套状态机（状态真源是 ReadAloudWiring）。
 *   2. 任何一步失败都不抛给页面：媒体卡片缺失属于「体验降级」，不该让朗读本身失败。
 *      失败原因记 lastError()，页面在需要时展示。
 *   3. 元数据里 assetId 必填，用 bookUrl 做稳定标识（同一本书在系统媒体库里保持同一条）。
 */

import { avSession } from '@kit.AVSessionKit';
import { image } from '@kit.ImageKit';
import { http } from '@kit.NetworkKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';

/** 页面注入的播控回调（对应锁屏/耳机/通知中心的按钮） */
export class MediaSessionHooks {
  /** 播放（系统要求开始播放） */
  onPlay: () => void = (): void => {
  };
  /**
   * 「快进 / 快退」键。
   *
   * 系统卡片的按键集合是固定的（play/pause/stop/playNext/playPrevious/
   * fastForward/rewind…），没有「上一段/下一段」这种粒度。这里把
   * fastForward/rewind 映射成**段级**跳转 —— 朗读的天然粒度就是句段，
   * 比按章跳更贴合听书习惯。
   */
  /** 快进（系统给秒数，默认 15） */
  onFastForward: (seconds: number) => void = (seconds: number): void => {
  };
  /** 快退（系统给秒数，默认 15） */
  onRewind: (seconds: number) => void = (seconds: number): void => {
  };
  /** 暂停 */
  onPause: () => void = (): void => {
  };
  /** 停止 */
  onStop: () => void = (): void => {
  };
  /** 下一段/下一章 */
  onNext: () => void = (): void => {
  };
  /** 上一段/上一章 */
  onPrevious: () => void = (): void => {
  };
}

/** 播放态（与系统 PlaybackState 的映射只在这一处做） */
export enum MediaPlaybackState {
  PLAYING = 'playing',
  PAUSED = 'paused',
  STOPPED = 'stopped',
}

/** 系统卡片快进/快退不带时间时用的默认秒数 */
const DEFAULT_SKIP_SECONDS: number = 15;

export class MediaSessionBridge {
  /**
   * 最近一个激活过的实例。
   *
   * 用途只有一个：朗读会话提升成全局以后，「停止朗读」可能发生在页面的
   * `onStop`、也可能发生在浮动条的关闭按钮上 —— 后者所在的页面（播放页）
   * 早就销毁了，拿不到它的实例。长时任务必须由这里统一收掉，
   * 否则通知栏会一直挂着「正在后台播放」。
   */
  private static lastActive: MediaSessionBridge | null = null;

  /** 朗读侧会话标签 */
  static readonly TAG_ALOUD: string = 'legado-read-aloud';
  /** 音频播放侧会话标签 */
  static readonly TAG_AUDIO: string = 'legado-audio-play';

  /**
   * 当前持有 AVSession / 长时任务的使用者标签（建会话时的 tag）。
   *
   * 朗读和音频共用同一份 shared 实例，两边的「停止」都可能被触发；
   * 没有这层归属判断时，一方 release 会把另一方的实况窗和后台保活一起拆掉。
   */
  private owner: string = '';

  /**
   * 会话代际：每次 start 自增。
   *
   * destroy() 收尾是异步的（stopKeepAlive / deactivate / destroy 三步 await）。
   * 若中途已有新会话接管，这个迟到的收尾会把**新会话**的后台保活停掉 ——
   * 表现是「实况窗看着好好的，熄屏约 30 秒后音频被系统冻结」。
   * 收尾前比对代际即可识别这种交错。
   */
  private epoch: number = 0;

  /** 当前持有者标签（供外部判断某次释放是否该由自己做） */
  ownerTag(): string {
    return this.owner;
  }

  /**
   * 全局共享实例。
   *
   * 原来是每个播放页 `new` 一个。这带来一个致命问题：**切到别的 App 时**
   * 播放页的 `aboutToDisappear` 会把它 destroy 掉，AVSession 一撤，
   * 系统就不再认为本应用在播音频，长时任务形同废纸 —— 后台播 30 秒左右被冻结。
   *
   * （改造前之所以能后台播，是因为会话和 AVSession 都还挂在没销毁的页面上。）
   *
   * 现在 AVSession 活到 `AloudSessionHolder.release()` 为止，与页面无关。
   */
  private static sharedInstance: MediaSessionBridge | null = null;

  /** 取全局共享的媒体会话（首次调用时创建） */
  static shared(): MediaSessionBridge {
    if (MediaSessionBridge.sharedInstance === null) {
      MediaSessionBridge.sharedInstance = new MediaSessionBridge();
    }
    return MediaSessionBridge.sharedInstance;
  }

  private session: avSession.AVSession | null = null;
  private errorText: string = '';
  private ffCb: ((time?: number) => void) | null = null;
  /** 本章估算时长（给进度条） */
  private durationMs: number = 0;
  private lastState: MediaPlaybackState = MediaPlaybackState.STOPPED;
  private lastPositionMs: number = 0;
  private lastSpeed: number = 1.0;
  private lastActiveItem: number | undefined = undefined;
  private coverCacheUrl: string = '';
  private coverCache: image.PixelMap | null = null;
  /** 最近一次成功解出的封面（会话层补推元数据时复用） */
  private lastCover: image.PixelMap | null = null;
  private rewCb: ((time?: number) => void) | null = null;
  /** 已设入系统队列的章节数（0 = 未设） */
  private queueSize: number = 0;
  /** 已注册的回调（destroy 时按引用注销，避免残留回调打到已销毁的会话） */
  private playCb: (() => void) | null = null;
  private pauseCb: (() => void) | null = null;
  private stopCb: (() => void) | null = null;
  private nextCb: (() => void) | null = null;
  private prevCb: (() => void) | null = null;
  /**
   * 是否已申请到长时任务。
   *
   * 只声明 module.json5 的 backgroundModes **不够**：不申请长时任务时，
   * 系统会在熄屏后把应用判成「静默后台播放」直接冻结 —— 真机日志：
   * `FROZEN_BY_SILENT_PLAYBACK` / `DOZE_BY_SILENT_PLAYBACK`（约熄屏 30 秒后）。
   */
  private keepAlive: boolean = false;
  /** 申请长时任务用的上下文（stopBackgroundRunning 需要同一个 Context） */
  private context: common.UIAbilityContext | null = null;

  /** 最近一次失败原因（空 = 没有失败） */
  lastError(): string {
    return this.errorText;
  }

  /** 是否已激活（媒体卡片可用） */
  isActive(): boolean {
    return this.session !== null;
  }

  /**
   * 声明播控中心要显示哪些控制元素 —— **声明什么，播控中心就亮什么**。
   *
   * 这是「上一章/下一章/上一段/下一段/收藏/循环」按钮能出现的关键：
   * 光注册 `onPlayNext` 之类的监听不够，系统不会替我们猜该显示几个键，
   * 必须主动声明。API 26 起提供 `setMediaCenterControlType`。
   */
  private async declareControls(session: avSession.AVSession): Promise<void> {
    const types: Array<avSession.AVMediaCenterControlType> = [
      'playPrevious', 'playNext', 'rewind', 'fastForward'
    ];
    try {
      await session.setMediaCenterControlType(types);
      console.info('[MediaSession] 已声明播控中心控件: ' + JSON.stringify(types));
    } catch (raw) {
      // 低版本没有这个接口，退回「按已注册指令自动决定」
      console.warn('[MediaSession] setMediaCenterControlType 不可用: '
        + MediaSessionBridge.reasonOf(raw));
    }
  }

  /** 外部同步本章时长（估算值，供进度条总长度） */
  updateDuration(durationMs: number): void {
    if (durationMs === this.durationMs) {
      return;
    }
    this.durationMs = durationMs;
    console.info('[MediaSession] playbackState.duration=' + durationMs + 'ms');
    this.pushStateOnly();
  }

  /** 只重推当前状态（状态字段变了但播放态没变时用） */
  private pushStateOnly(): void {
    // 还没开始播放时不要用占位状态去推：系统收到 STOPPED 会把进度条清掉，
    // 之后真正的 duration 就再也画不出来。
    if (this.lastState === MediaPlaybackState.STOPPED && this.durationMs <= 0) {
      return;
    }
    this.setState(this.lastState, this.lastPositionMs, this.lastSpeed, this.lastActiveItem)
      .catch((): void => {
      });
  }

  /**
   * 把播控回调挂到会话上（先解绑旧的，避免同一个会话上叠两份）。
   *
   * 每次 start 都要走这里：系统播控按钮只认最后一次注册的回调，
   * 而会话是长生命周期的单例，不重绑就会一直指向第一次的 hooks。
   */
  private bindHooks(session: avSession.AVSession, hooks: MediaSessionHooks): void {
    this.unbindHooks(session);
    // 回调第一行就打日志：按钮没反应时能立刻分清是「系统没把点击发过来」
    // 还是「发过来了但执行出错」。
    this.playCb = (): void => {
      console.info('[MediaSession] ⇢ play');
      hooks.onPlay();
    };
    this.pauseCb = (): void => {
      console.info('[MediaSession] ⇢ pause');
      hooks.onPause();
    };
    this.stopCb = (): void => {
      console.info('[MediaSession] ⇢ stop');
      hooks.onStop();
    };
    this.nextCb = (): void => {
      console.info('[MediaSession] ⇢ playNext');
      hooks.onNext();
    };
    this.prevCb = (): void => {
      console.info('[MediaSession] ⇢ playPrevious');
      hooks.onPrevious();
    };
    this.ffCb = (time?: number): void => {
      console.info('[MediaSession] ⇢ fastForward time=' + `${time}`);
      hooks.onFastForward(time !== undefined && time > 0 ? time : DEFAULT_SKIP_SECONDS);
    };
    this.rewCb = (time?: number): void => {
      console.info('[MediaSession] ⇢ rewind time=' + `${time}`);
      hooks.onRewind(time !== undefined && time > 0 ? time : DEFAULT_SKIP_SECONDS);
    };
    try {
      // 全部用事件式 on('xxx')，**不要**用 onPlay / onPlayNext 这类快捷方法。
      // lxmusic-harmony 的播控全部走事件式；快捷方法和 setMediaCenterControlType
      // 声明出来的控件对不上，点击不会回调到应用。
      session.on('play', this.playCb);
      session.on('pause', this.pauseCb);
      session.on('stop', this.stopCb);
      session.on('playNext', this.nextCb);
      session.on('playPrevious', this.prevCb);
      // fastForward / rewind 回调带 time 参数，签名必须收下
      session.on('fastForward', this.ffCb);
      session.on('rewind', this.rewCb);
      console.info('[MediaSession] 播控回调已注册: play/pause/stop/playNext/playPrevious/fastForward/rewind');
    } catch (raw) {
      this.errorText = MediaSessionBridge.reasonOf(raw);
      console.error('[MediaSession] 播控回调注册失败: ' + this.errorText);
    }
  }

  /** 解绑当前回调（会话即将销毁或准备重绑时调用） */
  private unbindHooks(session: avSession.AVSession): void {
    try {
      if (this.playCb !== null) {
        session.off('play', this.playCb);
      }
      if (this.pauseCb !== null) {
        session.off('pause', this.pauseCb);
      }
      if (this.stopCb !== null) {
        session.off('stop', this.stopCb);
      }
      if (this.nextCb !== null) {
        session.off('playNext', this.nextCb);
      }
      if (this.prevCb !== null) {
        session.off('playPrevious', this.prevCb);
      }
      if (this.ffCb !== null) {
        session.off('fastForward', this.ffCb);
      }
      if (this.rewCb !== null) {
        session.off('rewind', this.rewCb);
      }
    } catch (raw) {
      // 解绑失败不影响后续绑定，但留痕
      this.errorText = MediaSessionBridge.reasonOf(raw);
    }
    this.playCb = null;
    this.pauseCb = null;
    this.stopCb = null;
    this.nextCb = null;
    this.prevCb = null;
    this.ffCb = null;
    this.rewCb = null;
  }

  /**
   * 建立会话并激活。
   * @param context Ability 上下文（页面里用 getContext(this) as common.UIAbilityContext）
   * @param hooks 播控回调
   * @param tag 会话标识，同类应用内唯一即可
   */
  async start(context: common.UIAbilityContext, hooks: MediaSessionHooks,
    tag: string = 'legado-read-aloud'): Promise<boolean> {
    // 记录归属与代际：谁最后 start 谁持有这份共享会话；代际用于让
    // 迟到的 destroy 收尾识别出「已经有新会话接管了」。
    this.owner = tag;
    this.epoch++;
    if (this.session !== null) {
      // 会话还在，但**回调必须换成这一次的**。
      //
      // 原来这里直接 return true，回调还挂在建会话那一次的 hooks 上。
      // 换书 / 重进播放页时旧会话已经释放，系统卡片（含顶部实况窗）上的
      // 播放、暂停、上一章、下一章全都打到一个死对象上 —— 表现就是
      // 「实况窗的按钮点了没反应」。
      this.bindHooks(this.session, hooks);
      return true;
    }
    try {
      const created: avSession.AVSession = await avSession.createAVSession(context, tag, 'audio');
      this.bindHooks(created, hooks);
      await created.activate();
      // 打印 sessionId：媒体中心按钮若连到别的（残留）会话上，点击就不会回调
      // 到这里，这条日志是排查该情形的唯一线索。
      try {
        console.info('[MediaSession] sessionId=' + created.sessionId + ' tag=' + tag);
      } catch (raw) {
        console.warn('[MediaSession] sessionId 读取失败');
      }
      // 必须在 activate **之后**声明：会话没激活时，播控中心相关的声明会被
      // 会话服务拒掉（lxmusic-harmony 的注释也明确写了这一点）。
      await this.declareControls(created);
      // 注：AVSession 侧没有 getValidCommands / validCommandChange（都在
      // AVSessionController 上），应用无法查询系统认了哪些命令，只能靠
      // 各回调里打日志反推。
      this.session = created;
      this.errorText = '';
      // 会话建好后再申请长时任务：顺序反了的话，系统会先因"无音频会话"拒绝
      await this.startKeepAlive(context);
      return true;
    } catch (raw) {
      // 媒体会话拿不到不影响朗读本身，只记原因
      this.errorText = MediaSessionBridge.reasonOf(raw);
      this.session = null;
      return false;
    }
  }

  /** 元数据：书名 + 章节名（锁屏卡片标题/副标题） */
  async setMetadata(bookUrl: string, bookTitle: string, chapterTitle: string,
    cover?: image.PixelMap | null, durationMs?: number): Promise<void> {
    const session: avSession.AVSession | null = this.session;
    if (session === null) {
      return;
    }
    // AVMetadata / AVPlaybackState 都**没有 duration 字段**，系统卡片画不出
    // 总时长。只能把估算值写进副标题文本，当前时间则靠 position.elapsedTime
    // 交给系统自己走。
    let artistText: string = chapterTitle;
    if (durationMs !== undefined && durationMs > 0) {
      artistText = chapterTitle.length > 0
        ? `${chapterTitle} · 本章约 ${MediaSessionBridge.formatDuration(durationMs)}`
        : `本章约 ${MediaSessionBridge.formatDuration(durationMs)}`;
    }
    const metadata: avSession.AVMetadata = {
      assetId: bookUrl.length > 0 ? bookUrl : 'legado-unknown-book',
      title: bookTitle.length > 0 ? bookTitle : '朗读',
      artist: artistText,
      // 声明是音频类内容，媒体中心据此选卡片样式
      avQueueName: bookTitle
    };
    // duration 两个地方都要填，SDK 注释里写得很清楚：
    //   AVMetadata.duration      —— "used to automatically calculate playback
    //                                position"（毫秒），系统靠它推算进度
    //   AVPlaybackState.duration —— 进度条的总长度（毫秒）
    // 只填后者时进度条画不出来，因为系统拿不到总长。
    if (durationMs !== undefined && durationMs > 0) {
      metadata.duration = durationMs;
      this.durationMs = durationMs;
      console.info('[MediaSession] metadata.duration=' + durationMs + 'ms');
    }
    // 封面：实况窗/锁屏卡片左侧那张图。
    //
    // 系统只认 PixelMap 或本地 URI，**传 http 地址不会去拉**，所以调用方
    // 负责先解成 PixelMap。
    // 两个字段都填：不同卡片形态取的不一样（媒体中心用 mediaImage，
    // 队列/播放列表形态用 avQueueImage），只填一个会出现「有的地方有图
    // 有的地方没有」。
    if (cover !== undefined && cover !== null) {
      this.lastCover = cover;
    }
    // 会话层（页面销毁后仍在跑）补推元数据时拿不到封面，复用上一次解好的图，
    // 否则切章会把卡片上的封面顶掉变成灰块。
    if (this.lastCover !== null) {
      metadata.mediaImage = this.lastCover;
      metadata.avQueueImage = this.lastCover;
    }
    try {
      await session.setAVMetadata(metadata);
    } catch (raw) {
      this.errorText = MediaSessionBridge.reasonOf(raw);
    }
  }

  /**
   * 播放态 + 进度 + 倍速。
   *
   * @param activeItemId 当前在队列里的位置（章节下标）。给了系统才知道
   *   「上一章/下一章」该跳到哪一项，不给就只是状态更新。
   */
  async setState(state: MediaPlaybackState, positionMs: number, speed: number,
    activeItemId?: number): Promise<void> {
    const session: avSession.AVSession | null = this.session;
    if (session === null) {
      return;
    }
    const playbackState: avSession.AVPlaybackState = {
      state: MediaSessionBridge.toSystemState(state),
      speed: speed,
      position: {
        elapsedTime: positionMs > 0 ? positionMs : 0,
        updateTime: Date.now()
      }
    };
    if (activeItemId !== undefined && activeItemId >= 0) {
      playbackState.activeItemId = activeItemId;
    }
    // duration 是进度条的总长度（AVPlaybackState 里确实有，别只看 AVMetadata）
    if (this.durationMs > 0) {
      playbackState.duration = this.durationMs;
    }
    // 记住最近一次的值，供 pushStateOnly 原样重推
    this.lastState = state;
    this.lastPositionMs = positionMs;
    this.lastSpeed = speed;
    this.lastActiveItem = activeItemId;
    try {
      await session.setAVPlaybackState(playbackState);
    } catch (raw) {
      this.errorText = MediaSessionBridge.reasonOf(raw);
    }
  }

  /**
   * 设置播放队列 = 全书章节。
   *
   * **这是「上一章 / 下一章」按钮出现在系统卡片上的前提**：AVSession 只有在
   * 既有播放队列、又注册了 `playNext` / `playPrevious` 监听时，才会把这两个
   * 命令算进 validCommands，卡片才渲染对应按钮。只注册监听、不设队列，
   * 系统认为没有可跳的目标，按钮不会出来。
   */
  async setQueue(bookTitle: string, chapterTitles: string[]): Promise<void> {
    const session: avSession.AVSession | null = this.session;
    if (session === null || chapterTitles.length === 0) {
      return;
    }
    try {
      const items: avSession.AVQueueItem[] = [];
      for (let i = 0; i < chapterTitles.length; i++) {
        const raw: string = chapterTitles[i];
        const description: avSession.AVMediaDescription = {
          assetId: `chapter-${i}`,
          title: raw.length > 0 ? raw : `第 ${i + 1} 章`,
          subtitle: bookTitle
        };
        items.push({ itemId: i, description: description });
      }
      await session.setAVQueueItems(items);
      await session.setAVQueueTitle(bookTitle);
      this.queueSize = items.length;
    } catch (raw) {
      this.errorText = MediaSessionBridge.reasonOf(raw);
    }
  }

  /**
   * 把封面地址解成 PixelMap（系统卡片只认这个或本地 URI）。
   *
   * 网络封面必须自己下：`mediaImage` 传 http 地址系统不会去拉。
   * 结果按 URL 缓存 —— 换章会反复走这里，不能每次都下载+解码。
   */
  async loadCover(coverUrl: string): Promise<image.PixelMap | null> {
    if (coverUrl.length === 0) {
      return null;
    }
    if (this.coverCacheUrl === coverUrl && this.coverCache !== null) {
      return this.coverCache;
    }
    let pixelMap: image.PixelMap | null = null;
    try {
      if (coverUrl.startsWith('file://') || coverUrl.startsWith('/data')) {
        const src: image.ImageSource = image.createImageSource(coverUrl);
        pixelMap = await src.createPixelMap();
        src.release();
      } else if (coverUrl.startsWith('http')) {
        const request: http.HttpRequest = http.createHttp();
        try {
          const response: http.HttpResponse = await request.request(coverUrl, {
            method: http.RequestMethod.GET,
            expectDataType: http.HttpDataType.ARRAY_BUFFER,
            connectTimeout: 8000,
            readTimeout: 8000
          });
          const body: ArrayBuffer | string = response.result as ArrayBuffer | string;
          if (response.responseCode === 200 && body instanceof ArrayBuffer) {
            const src: image.ImageSource = image.createImageSource(body);
            pixelMap = await src.createPixelMap();
            src.release();
          } else {
            // 防盗链/404 都会走到这里：封面不显示时先看这条
            console.warn('[MediaSession] 封面下载失败 code=' + response.responseCode);
          }
        } finally {
          request.destroy();
        }
      }
    } catch (raw) {
      this.errorText = MediaSessionBridge.reasonOf(raw);
      pixelMap = null;
    }
    this.coverCacheUrl = coverUrl;
    this.coverCache = pixelMap;
    console.info('[MediaSession] cover ' + (pixelMap !== null ? 'ok' : 'null') + ' <- ' + coverUrl);
    return pixelMap;
  }

  /** 毫秒 → `12:30` / `1:02:30` */
  static formatDuration(ms: number): string {
    const total: number = Math.max(0, Math.round(ms / 1000));
    const hours: number = Math.floor(total / 3600);
    const minutes: number = Math.floor((total % 3600) / 60);
    const seconds: number = total % 60;
    const mm: string = minutes < 10 && hours > 0 ? `0${minutes}` : `${minutes}`;
    const ss: string = seconds < 10 ? `0${seconds}` : `${seconds}`;
    return hours > 0 ? `${hours}:${mm}:${ss}` : `${mm}:${ss}`;
  }

  /** 当前队列长度（0 = 没设过，卡片不会出现上一章/下一章） */
  queueLength(): number {
    return this.queueSize;
  }

  /** 释放会话（页面销毁 / 停止朗读时调用） */
  /**
   * 销毁会话。
   *
   * @param onlyOwner 只允许该标签的持有者销毁。朗读与音频共用同一份实例，
   *        不传就等于「谁都能拆」，一方停止会把另一方的实况窗连带拆掉 ——
   *        AloudSessionHolder 之前就是这样无条件 destroy 的。
   */
  async destroy(onlyOwner: string = ''): Promise<void> {
    if (onlyOwner.length > 0 && this.owner.length > 0 && this.owner !== onlyOwner) {
      console.info(`[MediaSession] destroy skipped: owner=${this.owner} caller=${onlyOwner}`);
      return;
    }
    const myEpoch: number = this.epoch;
    // 先同步摘掉引用：后续 start 会看到 null 并新建，不会被这里的异步收尾影响
    // （收尾只作用于下面的局部变量 session）。
    const session: avSession.AVSession | null = this.session;
    this.session = null;
    this.owner = '';
    if (session === null) {
      return;
    }
    // 解绑逻辑与重绑共用一份，避免两处走偏（注销失败不影响销毁）
    this.unbindHooks(session);
    this.queueSize = 0;
    // 代际已变 = 期间有新会话接管 → 绝不能停它的长时任务，
    // 否则新会话熄屏约 30 秒后被系统冻结（FROZEN_BY_SILENT_PLAYBACK）。
    if (myEpoch === this.epoch) {
      await this.stopKeepAlive();
    } else {
      console.info('[MediaSession] skip stopKeepAlive: 新会话已接管');
    }
    try {
      await session.deactivate();
      await session.destroy();
    } catch (raw) {
      this.errorText = MediaSessionBridge.reasonOf(raw);
    }
  }

  /**
   * 申请音频播放长时任务。
   * 失败只降级（前台朗读仍可用），原因记 lastError 供排查。
   */
  private async startKeepAlive(context: common.UIAbilityContext): Promise<void> {
    if (this.keepAlive) {
      return;
    }
    try {
      const info: wantAgent.WantAgentInfo = {
        wants: [{
          bundleName: context.abilityInfo.bundleName,
          abilityName: context.abilityInfo.name
        }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0
      };
      this.context = context;
      const agent = await wantAgent.getWantAgent(info);
      await backgroundTaskManager.startBackgroundRunning(context,
        backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK, agent);
      this.keepAlive = true;
      MediaSessionBridge.lastActive = this;
    } catch (raw) {
      this.errorText = '申请音频长时任务失败：' + MediaSessionBridge.reasonOf(raw);
      console.warn('[MediaSessionBridge] ' + this.errorText);
    }
  }

  /**
   * 释放长时任务（不释放会一直挂着一条「正在后台播放」通知）。
   *
   * 原来是 private 且全项目没有调用点 —— 申请了就永远不停。朗读会话现在
   * 脱离页面存活，「停止」可能由别的页面/浮动条触发，所以必须能外部调用。
   */
  async stopKeepAlive(): Promise<void> {
    if (!this.keepAlive) {
      return;
    }
    this.keepAlive = false;
    const ctx: common.UIAbilityContext | null = this.context;
    this.context = null;
    if (ctx === null) {
      return;
    }
    try {
      await backgroundTaskManager.stopBackgroundRunning(ctx);
    } catch (raw) {
      console.warn('[MediaSessionBridge] 释放长时任务失败: ' + MediaSessionBridge.reasonOf(raw));
    }
  }

  /**
   * 停掉最近一个激活实例的长时任务。
   *
   * 供 `AloudSessionHolder.release()` 调用 —— 那时播放页可能已经不在了。
   */
  /**
   * 收掉长时任务（静态，供拿不到实例的浮动条/旧页面调用）。
   *
   * @param onlyOwner 传了就只在该标签仍持有会话时才收。互斥切换后
   *        「朗读停止」可能晚于音频接管，此时收保活会把音频一起冻掉。
   */
  static async releaseKeepAlive(onlyOwner: string = ''): Promise<void> {
    const bridge: MediaSessionBridge | null = MediaSessionBridge.lastActive;
    if (bridge === null) {
      return;
    }
    if (onlyOwner.length > 0 && bridge.ownerTag().length > 0 && bridge.ownerTag() !== onlyOwner) {
      console.info(`[MediaSession] releaseKeepAlive skipped: owner=${bridge.ownerTag()} caller=${onlyOwner}`);
      return;
    }
    MediaSessionBridge.lastActive = null;
    await bridge.stopKeepAlive();
  }

  /** 本类的播放态 → 系统枚举 */
  static toSystemState(state: MediaPlaybackState): avSession.PlaybackState {
    if (state === MediaPlaybackState.PLAYING) {
      return avSession.PlaybackState.PLAYBACK_STATE_PLAY;
    }
    if (state === MediaPlaybackState.PAUSED) {
      return avSession.PlaybackState.PLAYBACK_STATE_PAUSE;
    }
    return avSession.PlaybackState.PLAYBACK_STATE_STOP;
  }

  private static reasonOf(raw: Object): string {
    const err: BusinessError = raw as BusinessError;
    if (err !== null && err !== undefined && err.message !== undefined) {
      return `${err.code}: ${err.message}`;
    }
    return `${raw}`;
  }
}
