/**
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/help/readaloud/BaseReadAloudService.kt
 *     → 「当前句 → 播完 → 下一句 → 本章完 → 下一章」的前进逻辑与状态（Started/Paused/Stopped）
 *   · app/src/main/java/io/legado/app/help/readaloud/（合成队列与预取）
 *     → 「播放当前句时后台合成下一句」的预取策略
 *   · app/src/main/java/io/legado/app/domain/model/readaloud/ReadAloudProgress.kt
 *     → 进度（章序号 + 章内字符位置）的表示
 *
 * 与 Kotlin 侧的差异（核心差异是**播放器不进这一层**）：
 *   1. legado 的朗读控制器是一个 Android `Service`，直接持有 ExoPlayer/MediaPlayer、
 *      Handler、Notification。这里把播放器能力收成 3 个方法的 `AudioSink` 接口注入：
 *      `play(data) / stop() / onEnd(cb)`。于是本文件**不 import 任何 @kit**，
 *      状态机可以在 Node 里用假 sink 完整跑一遍（播放、暂停、切章、预取断言都能测）。
 *      真正的 MediaKit 封装留给后续的播放器层（真机才能验证，见
 *      docs/UI-layer-verification-limits.md）。
 *   2. 预取时机从「固定超前 N 句」改成「当前句播放进度到 70%」：
 *      长句（十几秒）用固定句数预取会来不及，短句又会提前太多合成、浪费请求。
 *      进度由播放器层通过 `reportProgress()` 推进来（本文件不碰定时器）。
 *   3. 章节衔接：本章最后一句播完自动加载下一章（`autoNextChapter`）；
 *      空章节（正文为空 / 全是空白）自动跳过，最多跳 `maxChapterSkip` 章防死循环。
 *   4. 所有异步分支带 `runToken` 代次校验：stop/pause/next 之后，仍在飞行的合成结果
 *      一律丢弃，不会出现「停了还在播下一句」。
 *
 * 状态语义（四个状态，不留隐形状态）：
 *   IDLE    —— 未开始，或整本已播完（`hasFinished()` 为 true）
 *   PLAYING —— 正在播（`sink.play()` 已成功返回）
 *   PAUSED  —— 用户暂停，或合成/播放出错（`lastError()` 有值），位置保留
 *   STOPPED —— 用户主动停止，位置保留
 */

import { SpeechSegment, SpeechSplitter, SpeechSplitterConfig } from './SpeechSplitter';
// [跟读已停用] emitter 只用于跟读句子事件，恢复时取消本行注释
// import { emitter } from '@kit.BasicServicesKit';
import { TtsEngine, TtsEngineError } from './TtsEngine';
import { SpeechCache, SpeechCacheKeySpec, headSignatureOf } from './SpeechCache';
/** 朗读跟读悬浮窗的句子事件（跨窗口，同一应用进程） */
/** 朗读跟读悬浮窗的句子事件（跨窗口，同一应用进程） */
export const ALOUD_SENTENCE_EVENT: number = 0x5A3D001;


/* ══════════════════════════ 状态与接口 ══════════════════════════ */

/** 播放状态 */
export enum ReadAloudState {
  IDLE = 'idle',
  PLAYING = 'playing',
  PAUSED = 'paused',
  STOPPED = 'stopped',
}

/**
 * 播放器能力（注入）。
 *
 * 只有三个方法，因为朗读只需要三件事：放一段音频、停、告诉我放完了。
 * 暂停用 stop + 记住位置实现（重新 resume 会从当前句开头重放）——
 * 这是刻意的取舍：真机上「句内 seek」需要播放器支持按毫秒定位，
 * 而句级重放的体验损失只有半句。
 */
export interface AudioSink {
  /** 播放一段音频（Promise 在「开始播放」后 resolve，不必等播完） */
  play(data: ArrayBuffer): Promise<void>;
  /** 立即停止当前播放 */
  stop(): void;
  /** 注册「播放结束」回调；重复注册应覆盖（只留最后一个） */
  onEnd(cb: () => void): void;
}

/** 一章的朗读素材 */
export class ReadAloudChapter {
  /** 章节序号（BookChapter.index） */
  index: number = 0;
  /** 章节标题（朗读可选念，本控制器只做展示/回调） */
  title: string = '';
  /** 章节正文（已去 HTML 的语义文本） */
  content: string = '';

  constructor(index: number = 0, title: string = '', content: string = '') {
    this.index = index;
    this.title = title;
    this.content = content;
  }
}

/**
 * 章节读取能力（注入）。
 * 返回 null 表示「没有这一章」（全书结束 / 越界），控制器据此收尾。
 */
export interface ReadAloudChapterSource {
  loadChapter(chapterIndex: number): Promise<ReadAloudChapter | null>;
}

/** 当前播放位置（章内偏移供阅读器高亮用） */
export class ReadAloudPosition {
  chapterIndex: number = -1;
  chapterTitle: string = '';
  /** 段序号（= SpeechSegment.index） */
  segmentIndex: number = 0;
  /** 章内起点（含） */
  start: number = 0;
  /** 章内终点（不含） */
  end: number = 0;
  /** 当前段文本 */
  text: string = '';

  copy(): ReadAloudPosition {
    const p: ReadAloudPosition = new ReadAloudPosition();
    p.chapterIndex = this.chapterIndex;
    p.chapterTitle = this.chapterTitle;
    p.segmentIndex = this.segmentIndex;
    p.start = this.start;
    p.end = this.end;
    p.text = this.text;
    return p;
  }

  /** 是否是有效位置（还没开始播时为 false） */
  isValid(): boolean {
    return this.chapterIndex >= 0;
  }
}

/** 播放回调（UI 层实现；本文件不 import 任何 UI） */
export interface ReadAloudListener {
  onStateChanged(state: ReadAloudState): void;
  onPositionChanged(position: ReadAloudPosition): void;
  /** 出错（已转成一句人话，含引擎名/状态码） */
  onError(message: string): void;
  /** 一章播完（自动进下一章之前回调） */
  onChapterFinished(chapterIndex: number): void;
}

/** 空实现，方便不关心回调的调用方 */
export class NoopReadAloudListener implements ReadAloudListener {
  onStateChanged(state: ReadAloudState): void {
  }

  onPositionChanged(position: ReadAloudPosition): void {
  }

  onError(message: string): void {
  }

  onChapterFinished(chapterIndex: number): void {
  }
}

/**
 * 一段正文最终使用的引擎/音色路由（由装配层按角色解析）。
 *
 * 多角色朗读的关键：同一个会话里不同段可能落到不同 TtsEngine（系统 TTS / HTTP 源 / 云端），
 * 所以「音色 + 引擎实例 + 缓存用的 engineKey」必须作为一个整体一起返回，
 * 否则缓存会串、或者换了引擎却还在用旧实例。
 */
export class SpeechVoiceChoice {
  /** 本段实际用来合成音频的引擎；null = 用控制器默认引擎 */
  engine: TtsEngine | null = null;
  /** 本段进缓存 key 的引擎标识；空 = 用 config.engineKey */
  engineKey: string = '';
  /** 本段实际传给 synthesize 的 voice 标识；空 = 用 config.voice */
  voice: string = '';
  /** 音色目录 id（多角色时为 ReadAloudSpeech.id，用于诊断与 UI 展示） */
  voiceId: string = '';
  /** 引擎侧 speakerId（云端 voice name / HTTP 源 toneID） */
  speakerId: string = '';
  /** 是否用到了回退音色 */
  usedFallback: boolean = false;
  /** 音效预设解析出的音高倍率（1 = 不变声） */
  pitch: number = 1;
  /** 音效预设解析出的语速倍率（1 = 不变声，与用户倍速相乘） */
  speedFactor: number = 1;
  /** 进缓存 key 的音效标签（中性为 ''，避免不同变声预设共用旧音频） */
  effectTag: string = '';
  /** 混响档位（0 = 不加混响；仅作参数记录） */
  reverbPreset: number = 0;
  /** 金属音开关（仅作参数记录） */
  metal: boolean = false;
}

/** 控制器配置 */
export class ReadAloudControllerConfig {
  /** 书号（进缓存 key；同一本书的不同章节共享缓存目录） */
  bookUrl: string = '';
  /** 音色（进缓存 key；换音色即换缓存） */
  voice: string = '';
  /** 播放倍速，1.0 = 原速（进缓存 key） */
  speed: number = 1.0;
  /** 合成引擎标识（进缓存 key，如 `httpTts:12`） */
  engineKey: string = '';
  /** 预取触发点：当前句播放进度达到该比例就预取下句 */
  prefetchRatio: number = 0.7;
  /** 是否启用音频缓存 */
  useCache: boolean = true;
  /** 本章播完是否自动进下一章 */
  autoNextChapter: boolean = true;
  /** 连续空章节最多跳过多少章（防御：整本都是空正文时不要无限加载） */
  maxChapterSkip: number = 20;
  /** 切句配置 */
  splitterConfig: SpeechSplitterConfig = new SpeechSplitterConfig();
}

/* ══════════════════════════ 内部：一个待播单元 ══════════════════════════ */

/** 「下一段」的定位（可能跨章，所以带上章引用） */
class ReadAloudUnit {
  chapter: ReadAloudChapter;
  segment: SpeechSegment;
  segmentIndex: number;

  constructor(chapter: ReadAloudChapter, segment: SpeechSegment, segmentIndex: number) {
    this.chapter = chapter;
    this.segment = segment;
    this.segmentIndex = segmentIndex;
  }
}

/* ══════════════════════════ 控制器 ══════════════════════════ */

/**
 * 朗读播放控制器（状态机，不碰 UI、不碰 @kit）。
 *
 * 典型用法：
 * ```typescript
 * const ctrl = new ReadAloudController(sink, engine, chapterSource, cache);
 * ctrl.setListener(listener);
 * ctrl.setConfig(cfg);
 * await ctrl.start(12);            // 从第 12 章开头开始
 * // 播放器层每 200ms 报一次进度：
 * ctrl.reportProgress(playedMs / durationMs);
 * ```
 */
export class ReadAloudController {
  private sink: AudioSink;
  private engine: TtsEngine;
  private chapterSource: ReadAloudChapterSource;
  private cache: SpeechCache | null;
  /**
   * 「这段正文真正要念什么」的钩子。
   * 默认恒等；接线后由外层注入（多角色识别的标记要剥掉再念）。
   * 放在这里而不是直接读 prefs：控制器保持纯函数可测，prefs 由页面/装配层负责。
   */
  private speakText: (raw: string) => string = (raw: string): string => raw;
  /**
   * 「这段用哪个音色」的钩子。默认返回配置音色（等于多角色关闭）。
   * 接线后按角色/声音池取音色，多角色朗读才有区分度。
   */
  private speakVoice: (raw: string) => string = (raw: string): string => '';
  /**
   * 「这段用哪个引擎 + 哪个音色」的钩子（多角色路由）。
   * 优先级高于 speakVoice；传 null = 退回单引擎模式。
   * 放在这里而不是直接读 DB：控制器保持纯函数可测，角色绑定与目录由装配层负责。
   */
  private voiceRouter: ((raw: string, voice: string,
    segmentIndex?: number) => SpeechVoiceChoice | null) | null = null;
  /** 同一 unit 的路由缓存：一次合成里 cacheSpec / voiceOf / engineOf 会连查三次 */
  private routeUnit: ReadAloudUnit | null = null;
  private routeChoice: SpeechVoiceChoice | null = null;
  private config: ReadAloudControllerConfig;
  private listener: ReadAloudListener = new NoopReadAloudListener();

  private state: ReadAloudState = ReadAloudState.IDLE;
  private chapter: ReadAloudChapter | null = null;
  private segments: SpeechSegment[] = [];
  private cursor: number = 0;
  private lastErrorText: string = '';
  private finished: boolean = false;

  /** 代次：任何打断（stop/pause/next/previous/start）都 +1，飞行中的结果据此作废 */
  private runToken: number = 0;

  /** 预取缓存 */
  private prefetchedUnit: ReadAloudUnit | null = null;
  private prefetchedAudio: ArrayBuffer | null = null;
  private prefetchPromise: Promise<boolean> | null = null;
  /** 跨章预取时提前载入的下一章，避免切章时再读一次 */
  private pendingChapter: ReadAloudChapter | null = null;
  /** 预取/播放统计（测试与日志用） */
  private synthesizedCount: number = 0;
  private cacheHitCount: number = 0;
  private prefetchHitCount: number = 0;

  constructor(sink: AudioSink, engine: TtsEngine, chapterSource: ReadAloudChapterSource,
    cache?: SpeechCache) {
    this.sink = sink;
    this.engine = engine;
    this.chapterSource = chapterSource;
    this.cache = cache === undefined ? null : cache;
    this.config = new ReadAloudControllerConfig();
    // 只注册一次：sink 的 onEnd 回调指向控制器实例
    this.sink.onEnd(() => {
      this.handleSinkEnd();
    });
  }

  /* ────────────────── 注入 / 查询 ────────────────── */

  setListener(listener: ReadAloudListener): void {
    this.listener = listener === undefined || listener === null
      ? new NoopReadAloudListener() : listener;
  }

  setEngine(engine: TtsEngine): void {
    this.engine = engine;
    // 换引擎 = 换音色来源，预取结果作废
    this.clearPrefetch();
  }

  /** 注入「按段取音色」钩子（传 null = 全部用配置音色） */
  setSpeakVoice(hook: ((raw: string) => string) | null): void {
    this.speakVoice = hook === null ? (raw: string): string => '' : hook;
    this.routeUnit = null;
    this.routeChoice = null;
    this.clearPrefetch();
  }

  /**
   * 注入「按段路由到引擎 + 音色」钩子（传 null = 回到单引擎模式）。
   * 换路由 = 换合成来源，预取结果必须作废。
   */
  setVoiceRouter(hook: ((raw: string, voice: string,
    segmentIndex?: number) => SpeechVoiceChoice | null) | null): void {
    this.voiceRouter = hook;
    this.routeUnit = null;
    this.routeChoice = null;
    this.clearPrefetch();
  }

  /** 解析某一段的路由（同 unit 复用上次结果；钩子异常一律回退单引擎） */
  private voiceChoiceOf(unit: ReadAloudUnit): SpeechVoiceChoice | null {
    const hook: ((raw: string, voice: string,
      segmentIndex?: number) => SpeechVoiceChoice | null) | null = this.voiceRouter;
    if (hook === null) {
      return null;
    }
    if (this.routeUnit === unit) {
      return this.routeChoice;
    }
    let picked: SpeechVoiceChoice | null = null;
    try {
      picked = hook(unit.segment.text, this.config.voice, unit.segmentIndex);
    } catch (e) {
      console.warn('[ReadAloudRoute] hook error: ' + `${e}`);
      picked = null;
    }
    this.routeUnit = unit;
    this.routeChoice = picked;
    return picked;
  }

  /** 公开诊断入口：查看一段正文最终路由到哪个引擎/音色 */
  voiceRouteOf(raw: string, segmentIndex: number = 0): SpeechVoiceChoice | null {
    const hook: ((raw: string, voice: string,
      segmentIndex?: number) => SpeechVoiceChoice | null) | null = this.voiceRouter;
    if (hook === null) {
      return null;
    }
    try {
      return hook(raw, this.config.voice, segmentIndex);
    } catch (e) {
      return null;
    }
  }

  /** 当前这段实际使用的音色（ VoiceRouter 优先，其次 speakVoice，最后配置音色） */
  private voiceOf(unit: ReadAloudUnit): string {
    const choice: SpeechVoiceChoice | null = this.voiceChoiceOf(unit);
    if (choice !== null && choice.voice.length > 0) {
      return choice.voice;
    }
    const picked: string = this.speakVoice(unit.segment.text);
    return picked.length > 0 ? picked : this.config.voice;
  }

  /** 当前这段实际使用的合成引擎 */
  private engineOf(unit: ReadAloudUnit): TtsEngine {
    const choice: SpeechVoiceChoice | null = this.voiceChoiceOf(unit);
    if (choice !== null && choice.engine !== null) {
      return choice.engine;
    }
    return this.engine;
  }

  /** 当前这段进缓存 key 的引擎标识（多引擎混跑时不串缓存） */
  private engineKeyOf(unit: ReadAloudUnit): string {
    const choice: SpeechVoiceChoice | null = this.voiceChoiceOf(unit);
    if (choice !== null && choice.engineKey.length > 0) {
      return choice.engineKey;
    }
    return this.config.engineKey;
  }

  /** 注入「去标记后的朗读文本」钩子（传 null 恢复恒等） */
  setSpeakText(hook: ((raw: string) => string) | null): void {
    this.speakText = hook === null ? (raw: string): string => raw : hook;
  }

  setCache(cache: SpeechCache | null): void {
    this.cache = cache;
  }

  setConfig(config: ReadAloudControllerConfig): void {
    this.config = config;
    this.routeUnit = null;
    this.routeChoice = null;
  }

  getConfig(): ReadAloudControllerConfig {
    return this.config;
  }

  getState(): ReadAloudState {
    return this.state;
  }

  /** 整本是否已播完（自然结束，不是用户 stop） */
  hasFinished(): boolean {
    return this.finished;
  }

  /** 最近一次错误（成功推进后清空） */
  lastError(): string {
    return this.lastErrorText;
  }

  getChapter(): ReadAloudChapter | null {
    return this.chapter;
  }

  /** 当前章的切句结果（只读副本） */
  getSegments(): SpeechSegment[] {
    const out: SpeechSegment[] = [];
    for (let i: number = 0; i < this.segments.length; i++) {
      out.push(this.segments[i]);
    }
    return out;
  }

  getPosition(): ReadAloudPosition {
    const position: ReadAloudPosition = new ReadAloudPosition();
    if (this.chapter === null || this.cursor < 0 || this.cursor >= this.segments.length) {
      position.chapterIndex = this.chapter === null ? -1 : this.chapter.index;
      position.chapterTitle = this.chapter === null ? '' : this.chapter.title;
      return position;
    }
    const seg: SpeechSegment = this.segments[this.cursor];
    position.chapterIndex = this.chapter.index;
    position.chapterTitle = this.chapter.title;
    position.segmentIndex = seg.index;
    position.start = seg.start;
    position.end = seg.end;
    position.text = seg.text;
    return position;
  }

  /** 统计：合成次数 / 缓存命中 / 预取命中（诊断「预取到底有没有用」） */
  getSynthesizeCount(): number {
    return this.synthesizedCount;
  }

  getCacheHitCount(): number {
    return this.cacheHitCount;
  }

  getPrefetchHitCount(): number {
    return this.prefetchHitCount;
  }

  /* ────────────────── 播放控制 ────────────────── */

  /**
   * 开始朗读（或从指定段开始）。
   * @returns 是否成功开始；章不存在 / 正文为空 返回 false（状态回 IDLE）
   */
  async start(chapterIndex: number, segmentIndex: number = 0): Promise<boolean> {
    this.runToken++;
    const token: number = this.runToken;
    this.finished = false;
    this.lastErrorText = '';
    this.clearPrefetch();
    this.state = ReadAloudState.PLAYING;
    this.notifyState();

    const loaded: boolean = await this.loadChapterInternal(chapterIndex);
    if (token !== this.runToken) {
      return false;
    }
    if (!loaded) {
      // 章不存在：按「全书结束」处理，状态回 IDLE
      this.finishAll();
      return false;
    }
    this.cursor = ReadAloudController.clampIndex(segmentIndex, 0, this.segments.length - 1);
    this.skipBlankForward();
    return await this.playCurrent(token);
  }

  /**
   * 按**章内字符偏移**开始朗读。
   *
   * 与 `start(chapterIndex, segmentIndex)` 的区别：段索引要等章节加载、切句完成后才知道，
   * 调用方在加载前根本算不出该传几 —— 于是旧代码一律传 0，表现就是
   * 「点朗读总是从章节开头开始」，而不是从当前看到的那一行开始。
   *
   * 这里把「加载 → 切句 → 按偏移定位 → 开播」放在一个方法里，
   * 中途不会先播第 0 段再跳（那样会先响一句错的）。
   */
  async startAt(chapterIndex: number, charOffset: number): Promise<boolean> {
    this.runToken++;
    const token: number = this.runToken;
    this.finished = false;
    this.lastErrorText = '';
    this.clearPrefetch();
    this.state = ReadAloudState.PLAYING;
    this.notifyState();

    const loaded: boolean = await this.loadChapterInternal(chapterIndex);
    if (token !== this.runToken) {
      return false;
    }
    if (!loaded) {
      this.finishAll();
      return false;
    }
    this.cursor = ReadAloudController.indexOfOffset(this.segments, charOffset);
    this.skipBlankForward();
    return await this.playCurrent(token);
  }

  /**
   * 跳到指定**章内字符偏移**（不改变「是否在播」）。
   * 手动翻页时用它把朗读拽到新页首行。
   */
  async seekToOffset(charOffset: number): Promise<boolean> {
    if (this.chapter === null || this.segments.length === 0) {
      return false;
    }
    return await this.seekToSegment(ReadAloudController.indexOfOffset(this.segments, charOffset));
  }

  /**
   * 字符偏移 → 段索引（纯函数，可单测）。
   *
   * 规则：取**第一个「终点越过 offset」的段**，即包含该偏移的那一段；
   * 偏移落在段间空白里时也归到下一段（下一段确实从 offset 之后开始）。
   * 偏移超出章末 → 最后一段；章为空 → 0（调用方的 clampIndex 兜底）。
   */
  static indexOfOffset(segments: SpeechSegment[], offset: number): number {
    if (segments.length === 0) {
      return 0;
    }
    const pos: number = offset < 0 ? 0 : offset;
    for (let i = 0; i < segments.length; i++) {
      if (segments[i].end > pos) {
        return i;
      }
    }
    return segments.length - 1;
  }

  /** 从当前位置恢复（PAUSED / STOPPED 之后） */
  async resume(): Promise<boolean> {
    if (this.chapter === null || this.segments.length === 0) {
      return false;
    }
    if (this.state === ReadAloudState.PLAYING) {
      return true;
    }
    this.runToken++;
    this.lastErrorText = '';
    this.state = ReadAloudState.PLAYING;
    this.notifyState();
    return await this.playCurrent(this.runToken);
  }

  /** 暂停：停掉声音、保留位置与已合成的预取（暂停后恢复不需要重新合成） */
  pause(): void {
    if (this.state !== ReadAloudState.PLAYING) {
      return;
    }
    this.runToken++;
    this.sink.stop();
    this.state = ReadAloudState.PAUSED;
    this.notifyState();
  }

  /** 停止：停掉声音、位置保留（下次 resume 从当前句重放） */
  stop(): void {
    this.runToken++;
    this.sink.stop();
    this.clearPrefetch();
    this.state = ReadAloudState.STOPPED;
    this.notifyState();
  }

  /** 下一段（跨章）；播完后自动播 */
  async next(): Promise<boolean> {
    const unit: ReadAloudUnit | null = await this.resolveNextUnit();
    if (unit === null) {
      this.finishAll();
      return false;
    }
    this.runToken++;
    const token: number = this.runToken;
    this.adoptUnit(unit);
    this.state = ReadAloudState.PLAYING;
    this.notifyState();
    return await this.playCurrent(token);
  }

  /** 上一段（跨章：本章第一段时跳上一章最后一段） */
  async previous(): Promise<boolean> {
    this.runToken++;
    const token: number = this.runToken;
    this.clearPrefetch();
    if (this.cursor > 0) {
      // 往回也要跳过纯符号段，否则「上一段」会停在合成必失败的段上
      const prevIndex: number = ReadAloudController.prevSpeakableIndex(this.segments, this.cursor - 1);
      this.cursor = prevIndex >= 0 ? prevIndex : 0;
    } else if (this.chapter !== null) {
      const prevChapter: ReadAloudChapter | null = await this.loadChapterQuietly(this.chapter.index - 1);
      if (token !== this.runToken) {
        return false;
      }
      if (prevChapter === null) {
        // 已经是第一章第一段：从头重放当前段
        this.cursor = 0;
      } else {
        const segs: SpeechSegment[] = SpeechSplitter.split(prevChapter.content,
          this.config.splitterConfig);
        if (segs.length === 0) {
          this.cursor = 0;
        } else {
          this.chapter = prevChapter;
          this.segments = segs;
          const lastIndex: number = ReadAloudController.prevSpeakableIndex(segs, segs.length - 1);
          this.cursor = lastIndex >= 0 ? lastIndex : 0;
        }
      }
    } else {
      return false;
    }
    this.state = ReadAloudState.PLAYING;
    this.notifyState();
    return await this.playCurrent(token);
  }

  /** 跳到本章某段（不改变「是否在播」） */
  async seekToSegment(segmentIndex: number): Promise<boolean> {
    if (this.chapter === null || this.segments.length === 0) {
      return false;
    }
    this.runToken++;
    const token: number = this.runToken;
    this.clearPrefetch();
    this.cursor = ReadAloudController.clampIndex(segmentIndex, 0, this.segments.length - 1);
    this.skipBlankForward();
    // 先把位置通知出去，**再**合成。
    //
    // 原来只在这里 state 不是 PLAYING 时才 notifyPosition()，于是播放中跳段
    // 界面纹丝不动，要等 TTS 合成完（1-3 秒）才看得出变化。用户以为没反应就
    // 连点，每次点击都 ++runToken 把上一次的合成作废 —— 结果是永远播不出来
    // 任何一段，体感就是"快进快退完全没作用"。
    this.notifyPosition();
    if (this.state === ReadAloudState.PLAYING) {
      return await this.playCurrent(token);
    }
    return true;
  }

  /* ────────────────── 进度 / 预取 ────────────────── */

  /**
   * 播放器层推进播放进度（0~1）。
   * 到达 `prefetchRatio` 时预取下一段 —— 这样当前段播完时下一段音频已经在内存里，
   * 句间没有合成等待的静默间隙。
   */
  reportProgress(ratio: number): void {
    if (this.state !== ReadAloudState.PLAYING) {
      return;
    }
    const hasNext: boolean = this.hasPlayableNext();
    if (!ReadAloudController.shouldPrefetchAt(ratio, this.config.prefetchRatio, hasNext,
      this.prefetchPromise !== null)) {
      return;
    }
    // 预取失败不影响当前播放：吞掉错误（下一段真播时会重新合成并正常报错）
    this.prefetchPromise = this.prefetchNext().then((ok: boolean) => {
      this.prefetchPromise = null;
      return ok;
    }, (e: Object) => {
      this.prefetchPromise = null;
      return false;
    });
  }

  /** 预取的纯判定（可单独断言） */
  static shouldPrefetchAt(ratio: number, threshold: number, hasNext: boolean,
    inFlight: boolean): boolean {
    if (!hasNext || inFlight) {
      return false;
    }
    if (threshold <= 0 || threshold > 1) {
      return false;
    }
    return ratio >= threshold;
  }

  /** 播放进度 = 已播时长 / 总时长（时长未知时返回 0，调用方据此不预取） */
  static progressRatioOf(playedMs: number, durationMs: number): number {
    if (durationMs <= 0) {
      return 0;
    }
    if (playedMs <= 0) {
      return 0;
    }
    const ratio: number = playedMs / durationMs;
    return ratio > 1 ? 1 : ratio;
  }

  /**
   * 立即预取下一段（一般不用直接调；`reportProgress` 会自动触发）。
   * 公开出来是为了「进入章节前先预热」这种场景。
   *
   * 预取失败**不报错也不改状态**：当前段还在播，为了一次后台合成把播放暂停是错的。
   */
  async prefetchNext(): Promise<boolean> {
    if (this.chapter === null) {
      return false;
    }
    if (this.prefetchedAudio !== null && this.prefetchedUnit !== null) {
      return true;
    }
    const token: number = this.runToken;
    const unit: ReadAloudUnit | null = await this.resolveNextUnit();
    if (unit === null || token !== this.runToken) {
      return false;
    }
    const audio: ArrayBuffer | null = await this.loadAudio(unit, false);
    if (audio === null || token !== this.runToken) {
      return false;
    }
    this.prefetchedUnit = unit;
    this.prefetchedAudio = audio;
    return true;
  }

  /* ────────────────── 内部：播放与推进 ────────────────── */

  /** 播当前段；返回是否成功开始播放 */
  /**
   * 把 cursor 向后推到第一个可朗读段。
   * 定位入口（start / startAt / seekToSegment）算出的段可能正好是纯符号 / 纯 emoji 段，
   * 直接合成会失败并卡死朗读；推到后面没有可朗读段时保持原位，
   * 由 `playCurrent` 的兜底分支交给跨章逻辑。
   */
  private skipBlankForward(): void {
    if (this.cursor < 0 || this.cursor >= this.segments.length) {
      return;
    }
    if (!this.segments[this.cursor].isBlank()) {
      return;
    }
    const idx: number = ReadAloudController.nextSpeakableIndex(this.segments, this.cursor);
    if (idx >= 0) {
      this.cursor = idx;
    }
  }

  private async playCurrent(token: number): Promise<boolean> {
    if (this.chapter === null || this.cursor < 0 || this.cursor >= this.segments.length) {
      return false;
    }
    const chapter: ReadAloudChapter = this.chapter;
    const seg: SpeechSegment = this.segments[this.cursor];
    if (seg.isBlank()) {
      // 本章后面已无可朗读段（定位入口已尝试向后推过）：交给 next() 走跨章/收尾。
      // 绝不能把纯符号段送去合成 —— 合成必失败、控制器落到 PAUSED、点「下一段」也切不动。
      return await this.next();
    }
    const unit: ReadAloudUnit = new ReadAloudUnit(chapter, seg, this.cursor);

    let audio: ArrayBuffer | null = null;
    // 预取命中：位置对得上就直接用，省一次合成
    if (this.prefetchedAudio !== null && this.prefetchedUnit !== null
      && this.prefetchedUnit.chapter.index === chapter.index
      && this.prefetchedUnit.segmentIndex === this.cursor) {
      audio = this.prefetchedAudio;
      this.prefetchHitCount++;
      this.clearPrefetch();
    } else {
      // 预取还在飞：等它（它可能就是这一段的音频）
      if (this.prefetchPromise !== null) {
        try {
          await this.prefetchPromise;
        } catch (e) {
          // 预取失败无所谓，下面会自己合成
        }
        if (token !== this.runToken) {
          return false;
        }
        if (this.prefetchedAudio !== null && this.prefetchedUnit !== null
          && this.prefetchedUnit.chapter.index === chapter.index
          && this.prefetchedUnit.segmentIndex === this.cursor) {
          audio = this.prefetchedAudio;
          this.prefetchHitCount++;
          this.clearPrefetch();
        }
      }
      if (audio === null) {
        audio = await this.loadAudio(unit, true);
      }
    }
    if (token !== this.runToken) {
      return false;
    }
    if (audio === null) {
      return false; // loadAudio 里已经报错并切到 PAUSED
    }
    this.lastErrorText = '';
    this.notifyPosition();
    try {
      await this.sink.play(audio);
      return true;
    } catch (e) {
      this.fail(ReadAloudController.describeError(e));
      return false;
    }
  }

  /**
   * 取一段音频：先缓存，再合成。
   * @param reportError true 表示这是「正在播的那一段」，失败要切 PAUSED 并上报；
   *        false 用于预取 —— 预取失败只在下次真要播时再报，不该打断当前播放。
   */
  private async loadAudio(unit: ReadAloudUnit, reportError: boolean): Promise<ArrayBuffer | null> {
    const spec: SpeechCacheKeySpec = this.cacheSpec(unit);
    if (this.cache !== null && this.config.useCache) {
      const hit: ArrayBuffer | null = await this.cache.get(spec);
      if (hit !== null && hit.byteLength > 0) {
        this.cacheHitCount++;
        return hit;
      }
    }
    try {
      // [跟读已停用] 暂时不发跟读句子事件，恢复时取消下面整段注释
      // try {
      //   const filter: emitter.InnerEvent = { eventId: ALOUD_SENTENCE_EVENT };
      //   const payload: emitter.EventData = { data: { text: this.speakText(unit.segment.text) } };
      //   emitter.emit(filter, payload);
      // } catch (raw) {
      // }
      const choice: SpeechVoiceChoice | null = this.voiceChoiceOf(unit);
      console.info(`[ReadAloudRoute] router=${this.voiceRouter !== null}`
        + ` engine=${this.engineKeyOf(unit)} voice=${this.voiceOf(unit)}`
        + ` voiceId=${choice === null ? '' : choice.voiceId}`
        + ` fallback=${choice === null ? false : choice.usedFallback}`
        + ` effect=${choice === null ? '' : choice.effectTag}`
        + ` text=${this.speakText(unit.segment.text).substring(0, 24)}`);
      const engine: TtsEngine = this.engineOf(unit);
      const speedFactor: number = choice === null ? 1 : choice.speedFactor;
      const pitch: number = choice === null ? 1 : choice.pitch;
      const audio: ArrayBuffer = await engine.synthesize(this.speakText(unit.segment.text),
        this.voiceOf(unit), this.config.speed * (speedFactor > 0 ? speedFactor : 1), pitch);
      this.synthesizedCount++;
      if (audio.byteLength === 0) {
        if (reportError) {
          this.fail('合成结果为空音频');
        }
        return null;
      }
      if (this.cache !== null && this.config.useCache) {
        await this.cache.put(spec, audio);
      }
      return audio;
    } catch (e) {
      if (reportError) {
        this.fail(ReadAloudController.describeError(e));
      }
      return null;
    }
  }

  /** 播放器报「播完了」 */
  private handleSinkEnd(): void {
    if (this.state !== ReadAloudState.PLAYING) {
      return; // 用户已暂停/停止：这次结束事件作废
    }
    this.advanceAfterEnd();
  }

  /** 段结束 → 下一段 / 下一章 / 收尾 */
  private async advanceAfterEnd(): Promise<void> {
    const token: number = this.runToken;
    // 先把可能在飞的预取等完，避免「刚结束就开始合成同一段」
    if (this.prefetchPromise !== null) {
      try {
        await this.prefetchPromise;
      } catch (e) {
        // 预取失败忽略
      }
    }
    if (token !== this.runToken) {
      return;
    }
    const isLastInChapter: boolean = this.cursor + 1 >= this.segments.length;
    if (!isLastInChapter) {
      this.cursor++;
      await this.playCurrent(this.runToken);
      return;
    }
    const currentIndex: number = this.chapter === null ? -1 : this.chapter.index;
    this.listener.onChapterFinished(currentIndex);
    if (!this.config.autoNextChapter) {
      this.finishAll();
      return;
    }
    // 跨章：优先用预取时已经载入的下一章
    const nextChapter: ReadAloudChapter | null = await this.takeNextChapter(currentIndex);
    if (token !== this.runToken) {
      return;
    }
    if (nextChapter === null) {
      this.finishAll();
      return;
    }
    this.chapter = nextChapter;
    this.segments = SpeechSplitter.split(nextChapter.content, this.config.splitterConfig);
    this.cursor = 0;
    this.clearPrefetch();
    await this.playCurrent(this.runToken);
  }

  /** 取下一章：优先用跨章预取留下的 pendingChapter */
  private async takeNextChapter(currentIndex: number): Promise<ReadAloudChapter | null> {
    const pending: ReadAloudChapter | null = this.pendingChapter;
    if (pending !== null && pending.index === currentIndex + 1) {
      this.pendingChapter = null;
      return pending;
    }
    this.pendingChapter = null;
    return await this.loadChapterQuietly(currentIndex + 1);
  }

  /** 解析「下一段」（可能跨章，会顺手把下一章留在 pendingChapter 里） */
  private async resolveNextUnit(): Promise<ReadAloudUnit | null> {
    if (this.chapter === null || this.segments.length === 0) {
      return null;
    }
    if (this.cursor + 1 < this.segments.length) {
      // 跳过纯符号/纯 emoji 段：它们合成必失败（见 nextSpeakableIndex）
      const nextIndex: number = ReadAloudController.nextSpeakableIndex(this.segments, this.cursor + 1);
      if (nextIndex >= 0) {
        return new ReadAloudUnit(this.chapter, this.segments[nextIndex], nextIndex);
      }
      // 本章后面全是纯符号段：落到下面的跨章分支继续找
    }
    if (!this.config.autoNextChapter) {
      return null;
    }
    const nextChapter: ReadAloudChapter | null = await this.takeNextChapter(this.chapter.index);
    if (nextChapter === null) {
      return null;
    }
    const segs: SpeechSegment[] = SpeechSplitter.split(nextChapter.content,
      this.config.splitterConfig);
    // 下一章开头可能也是纯符号段，同样跳过
    const firstIndex: number = ReadAloudController.nextSpeakableIndex(segs, 0);
    if (firstIndex < 0) {
      return null;
    }
    this.pendingChapter = nextChapter;
    return new ReadAloudUnit(nextChapter, segs[firstIndex], firstIndex);
  }

  /** 采用一个 unit 作为当前位置（next()/跨章跳转用） */
  private adoptUnit(unit: ReadAloudUnit): void {
    if (this.chapter === null || this.chapter.index !== unit.chapter.index) {
      this.chapter = unit.chapter;
      const segs: SpeechSegment[] = SpeechSplitter.split(unit.chapter.content,
        this.config.splitterConfig);
      this.segments = segs.length > 0 ? segs : this.segments;
      if (this.pendingChapter !== null && this.pendingChapter.index === unit.chapter.index) {
        this.pendingChapter = null;
      }
    }
    this.cursor = ReadAloudController.clampIndex(unit.segmentIndex, 0, this.segments.length - 1);
  }

  /* ────────────────── 内部：章节加载 ────────────────── */

  /**
   * 加载章节并切句；空章节自动跳过（最多 maxChapterSkip 章）。
   * 返回 false 表示 index 之后再也找不到有正文的章节。
   */
  private async loadChapterInternal(chapterIndex: number): Promise<boolean> {
    let index: number = chapterIndex;
    let skipped: number = 0;
    while (skipped <= this.config.maxChapterSkip) {
      const chapter: ReadAloudChapter | null = await this.loadChapterQuietly(index);
      if (chapter === null) {
        return false;
      }
      const segs: SpeechSegment[] = SpeechSplitter.split(chapter.content,
        this.config.splitterConfig);
      if (segs.length > 0) {
        this.chapter = chapter;
        this.segments = segs;
        this.cursor = 0;
        if (this.pendingChapter !== null && this.pendingChapter.index === chapter.index) {
          this.pendingChapter = null;
        }
        return true;
      }
      index++;
      skipped++;
    }
    return false;
  }

  /** 读一章；失败（抛异常）当「没有这一章」，但把错误记下来 */
  private async loadChapterQuietly(chapterIndex: number): Promise<ReadAloudChapter | null> {
    try {
      const chapter: ReadAloudChapter | null = await this.chapterSource.loadChapter(chapterIndex);
      return chapter;
    } catch (e) {
      this.fail(ReadAloudController.describeError(e));
      return null;
    }
  }

  /* ────────────────── 内部：杂项 ────────────────── */

  /** 缓存 key（书 + 章序号 + 段序号 + 引擎 + 音色 + 倍速 + 音效标签） */
  private cacheSpec(unit: ReadAloudUnit): SpeechCacheKeySpec {
    const choice: SpeechVoiceChoice | null = this.voiceChoiceOf(unit);
    const speedFactor: number = choice === null ? 1
      : (choice.speedFactor > 0 ? choice.speedFactor : 1);
    const effectTag: string = choice === null ? '' : choice.effectTag;
    return new SpeechCacheKeySpec(
      this.config.bookUrl,
      unit.chapter.index,
      unit.segmentIndex,
      this.engineKeyOf(unit),
      // 用「这段实际用的音色」而不是全局音色：多角色时不同角色不共用缓存
      this.voiceOf(unit),
      SpeechCacheKeySpec.percentOf(this.config.speed * speedFactor),
      // 去标记后的文本才算缓存 key；音效标签一并进签名，避免换预设复用旧音频
      headSignatureOf(this.speakText(unit.segment.text)) + effectTag,
    );
  }

  private hasPlayableNext(): boolean {
    if (this.segments.length === 0) {
      return false;
    }
    // 后面还有可朗读段才算「有下一段」，纯符号段不该触发预取
    if (ReadAloudController.nextSpeakableIndex(this.segments, this.cursor + 1) >= 0) {
      return true;
    }
    return this.config.autoNextChapter;
  }

  private clearPrefetch(): void {
    this.prefetchedUnit = null;
    this.prefetchedAudio = null;
    this.prefetchPromise = null;
    this.pendingChapter = null;
  }

  /** 整本收尾：状态回 IDLE，位置保留（下次 start 重新开始） */
  private finishAll(): void {
    this.state = ReadAloudState.IDLE;
    this.finished = true;
    this.clearPrefetch();
    this.notifyState();
  }

  /** 报错：记文案、切 PAUSED（让用户能 resume 重试），通知 listener */
  private fail(message: string): void {
    this.lastErrorText = message;
    this.state = ReadAloudState.PAUSED;
    this.notifyState();
    this.listener.onError(message);
  }

  private notifyState(): void {
    this.listener.onStateChanged(this.state);
  }

  private notifyPosition(): void {
    this.listener.onPositionChanged(this.getPosition());
  }

  /**
   * 从 `from` 起（含）向后找第一个**可朗读**段的索引；找不到返回 -1。
   *
   * 为什么要跳：纯符号 / 纯 emoji 段（`segment.isBlank()`）送进系统 TTS 会合成失败，
   * 控制器落到 PAUSED，用户点「下一段」也切不动 —— 朗读就卡死在这一段。
   *
   * 为什么不在切分层丢掉：切分器丢了就是丢正文（违背它「不丢字」的契约）。
   * 所以「保留段、播放时跳过」是唯一两边都不亏的做法，职责就在这里。
   */
  static nextSpeakableIndex(segments: SpeechSegment[], from: number): number {
    const start: number = from < 0 ? 0 : Math.floor(from);
    for (let i = start; i < segments.length; i++) {
      if (!segments[i].isBlank()) {
        return i;
      }
    }
    return -1;
  }

  /** 从 `from` 起（含）向前找第一个可朗读段的索引；找不到返回 -1 */
  static prevSpeakableIndex(segments: SpeechSegment[], from: number): number {
    const start: number = from > segments.length - 1 ? segments.length - 1 : Math.floor(from);
    for (let i = start; i >= 0; i--) {
      if (!segments[i].isBlank()) {
        return i;
      }
    }
    return -1;
  }

  /** 下标钳制 */
  static clampIndex(value: number, min: number, max: number): number {
    if (max < min) {
      return min;
    }
    if (value < min) {
      return min;
    }
    if (value > max) {
      return max;
    }
    return Math.round(value);
  }

  /**
   * 错误 → 一句能贴进日志的人话。
   * TtsEngineError 会把引擎名与状态码带出来（这是排查「哪个源炸了」的唯一线索）。
   */
  static describeError(e: Object | null | undefined): string {
    if (e === null || e === undefined) {
      return '未知错误';
    }
    const engineError: TtsEngineError = e as TtsEngineError;
    if (engineError.engineName !== undefined && engineError.engineName.length > 0
      && engineError.statusCode !== undefined) {
      const detail: string = engineError.detail !== undefined && engineError.detail.length > 0
        ? `（${engineError.detail}）` : '';
      // statusCode === 0 表示「没走到 HTTP 层」（系统引擎失败 / 网络未发出），
      // 这时拼 "HTTP 0" 是误导 —— 用户看到「系统朗读 合成失败：HTTP 0」完全
      // 无从判断。改为露出引擎自己给的 message。
      if (engineError.statusCode === 0 && engineError.message !== undefined
        && engineError.message.length > 0) {
        return `${engineError.engineName} 合成失败: ${engineError.message}${detail}`;
      }
      return `${engineError.engineName} 合成失败: HTTP ${engineError.statusCode}${detail}`;
    }
    const err: Error = e as Error;
    if (err.message !== undefined && err.message.length > 0) {
      return err.message;
    }
    return `${e}`;
  }
}
