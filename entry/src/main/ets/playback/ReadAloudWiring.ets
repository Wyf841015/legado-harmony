/**
 * 朗读页的「装配层」：把 readaloud/ 的四个纯逻辑件、真机播放器、章节来源、引擎配置接成一个能用的会话。
 *
 * 分工（为什么不在页面里写）：
 *   · `readaloud/ReadAloudController.ets`（851 行）负责状态机与预取，**不认识 UI、不认识 @kit**；
 *   · `playback/AvPlayerSink.ets` 负责真机出声（MediaKit，只能真机验证）；
 *   · `playback/TtsEngineStore.ets` 负责「用户配了哪些引擎」的存取与实例化；
 *   · 本文件把这三者 + 章节来源按 handoff 文档 §2 的装配示例接起来，
 *     并给页面提供一组「不含 ArkUI 的普通方法」——所以这一层能被 .compiler 完整类型检查。
 *     页面（ReadAloudPage.ets）只剩 bind 与事件转发。
 *
 * 章节来源为什么复用 `viewmodel/ReadBookViewModel`：
 *   正文是「缓存 → 本地文件 → 书源网络」三路加载（`loadRawContent`），
 *   这套链路、替换规则、繁简转换都已经实现并在 P4 验证过。朗读再去写一遍等于复制一份
 *   会漂移的实现；这里只调它，不复制它。
 */

import { BookChapter } from '../core/BookChapter';
import { DbProvider } from '../data/db/DbProvider';
import { BookDao } from '../data/dao/BookDao';
import { ReadBookViewModel } from '../viewmodel/ReadBookViewModel';
import {
  ReadAloudChapter,
  ReadAloudChapterSource,
  ReadAloudController,
  ReadAloudControllerConfig,
  ReadAloudListener,
  NoopReadAloudListener,
  ReadAloudPosition,
  ReadAloudState,
} from '../readaloud/ReadAloudController';
import { SpeechVoiceChoice } from '../readaloud/ReadAloudController';
import { RoutedSpeechVoice, SpeechEngineRoute, SpeechIdentity, SpeechVoiceRouter } from
  '../readaloud/SpeechVoiceRouter';
import { ReadAloudSpeech } from '../core/ReadAloudSpeech';
import { SpeechSegment } from '../readaloud/SpeechSplitter';
import { propagateRoleMarkers } from '../readaloud/SpeechRolePropagation';
import { SpeechCache } from '../readaloud/SpeechCache';
import { createFileSpeechCache } from '../readaloud/FileSpeechCacheStore';
import {
  AudioDownloadService, AudioDownloadResult, AudioDownloadSegmentRoute, ChapterAudioProgress,
  ReadAloudAudioDownloadDao
} from '../data/dao/ReadAloudAudioDownloadDao';
import { relationalStore } from '@kit.ArkData';
import { TtsEngineStore } from './TtsEngineStore';
import { MediaSessionBridge, MediaPlaybackState } from './MediaSessionBridge';
import { TtsEngineConfig } from './TtsEngineStore';
import { TtsEngineKind } from '../readaloud/TtsEngine';
import { SystemTtsEngine } from '../readaloud/SystemTtsEngine';
import { CastSyntaxConfig, speakTextOf, speakPlanOf } from '../core/CastSyntax';
import {
  CastVoiceBinding, CastVoiceMatch, resolveCastVoice, injectRoleMarkers, CastInjectResult,
  CastRuleSpec, assignRolesByRules
} from '../core/CastMarkup';
import { ChapterRoleAssignment } from '../core/ChapterRoleAssignment';
import { SpeakerCharacterSpec, resolveLocalSpeakers } from '../core/LocalSpeakerResolver';
import { detectAutoSpeakers } from '../core/AutoCastDetector';
import { VoiceEffectPreset } from '../core/VoiceEffectPreset';
import { rotatedVoiceOf } from '../core/VoicePoolRotation';
import { resolveVoiceEffectParams } from '../core/VoiceEffectResolver';
import { AvPlayerSink } from './AvPlayerSink';

/* ══════════════════════════ 路由参数 ══════════════════════════ */

/** 朗读页入参（阅读页弹层进入时通过 router.pushUrl({ params }) 传） */
export class ReadAloudRouteParams {
  /** 书地址（缓存 key 的一部分，必填） */
  bookUrl: string = '';
  /** 从第几章开始（-1 = 用 ViewModel 记住的上次阅读章节） */
  chapterIndex: number = -1;
  /** 从第几段开始（0 = 章首） */
  segmentIndex: number = 0;
  /**
   * 从章内第几个字符开始（-1 = 不用，按 segmentIndex 走）。
   *
   * 阅读页只知道「当前页第一段在章内的字符偏移」，算不出段序号
   * （段要等章节加载 + 切句后才有），所以传偏移、由会话侧换算。
   * 有这个参数才能「从当前页接着读」，否则只能从章首开始。
   */
  charOffset: number = -1;

  /**
   * 从 router.getParams() 的结果里取参数。
   * 参数缺失/类型不对一律退到默认值 —— 朗读页不该因为少一个参数就打不开。
   */
  static from(raw: ESObject): ReadAloudRouteParams {
    const params: ReadAloudRouteParams = new ReadAloudRouteParams();
    if (raw === null || raw === undefined) {
      return params;
    }
    const record: Record<string, ESObject> = raw as Record<string, ESObject>;
    const bookUrl: ESObject = record['bookUrl'];
    if (typeof bookUrl === 'string') {
      params.bookUrl = bookUrl as string;
    }
    params.chapterIndex = ReadAloudRouteParams.intOf(record['chapterIndex'], -1);
    params.segmentIndex = ReadAloudRouteParams.intOf(record['segmentIndex'], 0);
    if (params.segmentIndex < 0) {
      params.segmentIndex = 0;
    }
    params.charOffset = ReadAloudRouteParams.intOf(record['charOffset'], -1);
    return params;
  }

  /** 宽松取整数（数字/数字字符串都认，其余走默认值） */
  private static intOf(value: ESObject, def: number): number {
    if (value === null || value === undefined) {
      return def;
    }
    if (typeof value === 'number') {
      const n: number = value as number;
      return Number.isNaN(n) ? def : Math.round(n);
    }
    if (typeof value === 'string') {
      const parsed: number = Number.parseInt(value as string, 10);
      return Number.isNaN(parsed) ? def : parsed;
    }
    return def;
  }
}

/* ══════════════════════════ 章节来源 ══════════════════════════ */

/**
 * 把 `ReadBookViewModel` 适配成 `ReadAloudChapterSource`。
 *
 * 契约（见 ReadAloudController）：返回 null = 「没有这一章」，
 * 控制器据此收尾或跳过空章。所以这里正文为空也返回 null ——
 * 让控制器走它自己的「跳过空章（最多 20 章）」逻辑，而不是让 UI 去判断。
 */
export class ReaderChapterSource implements ReadAloudChapterSource {
  private vm: ReadBookViewModel;
  /** 多角色符号配置（null = 不注入） */
  private castSyntax: CastSyntaxConfig | null = null;
  /** 取某一章的「哪句归谁」；null = 没有分配表可读 */
  private assignmentLoader: ((chapterIndex: number) => Promise<ChapterRoleAssignment[]>) | null = null;
  /** 正则规则（分配表为空时按规则即时生成；空 = 不用规则） */
  private castRules: CastRuleSpec[] = [];
  /** 书范围标识（书名/源地址，用于规则的 scope 判定） */
  private bookScope: string = '';
  /** 本地人物档案（分配表与正则规则都没命中时，按对话引导语自动识别） */
  private localSpeakers: SpeakerCharacterSpec[] = [];
  /** 免配置自动角色：从正文引导语里抽人名 → 会话负责按音色目录分配 */
  private autoCastBinder: ((names: string[]) => CastVoiceBinding[]) | null = null;
  private autoCastSink: ((bindings: CastVoiceBinding[]) => void) | null = null;
  private autoCastActive: boolean = false;

  constructor(vm: ReadBookViewModel) {
    this.vm = vm;
  }

  /** 注入自动角色音色分配器（names → bindings；sink 回写会话） */
  setAutoCast(binder: ((names: string[]) => CastVoiceBinding[]) | null,
    sink: ((bindings: CastVoiceBinding[]) => void) | null): void {
    this.autoCastBinder = binder;
    this.autoCastSink = sink;
  }

  autoCastReady(): boolean {
    return this.autoCastBinder !== null;
  }

  autoCastActiveCount(): number {
    return this.autoCastActive ? 1 : 0;
  }

  /** 自动识别说话人是否启用（供朗读模式状态卡判断） */
  setAutoCastActive(active: boolean): void {
    this.autoCastActive = active;
  }

  /** 注入人物档案，用于自动识别对话角色（空数组 = 关闭本地识别） */
  setLocalSpeakers(characters: SpeakerCharacterSpec[]): void {
    this.localSpeakers = characters === null || characters === undefined ? [] : characters;
  }

  /** 注入正则规则（分配表没数据时的兜底来源） */
  setCastRules(rules: CastRuleSpec[], bookScope: string): void {
    this.castRules = rules === null || rules === undefined ? [] : rules;
    this.bookScope = bookScope;
  }

  /** 当前已注入的正则规则数（朗读页状态展示用） */
  castRuleCount(): number {
    return this.castRules.length;
  }

  /** 当前已注入的本地人物档案数（朗读页状态展示用） */
  localSpeakerCount(): number {
    return this.localSpeakers.length;
  }

  /** 注入多角色所需的两样东西（符号配置 + 分配来源） */
  setCastInjection(config: CastSyntaxConfig | null,
    loader: ((chapterIndex: number) => Promise<ChapterRoleAssignment[]>) | null): void {
    this.castSyntax = config;
    this.assignmentLoader = loader;
  }

  /** 章节总数（0 = 书还没打开/目录为空） */
  chapterCount(): number {
    return this.vm.chapters.length;
  }

  /** 是否已经能读（目录非空） */
  isReady(): boolean {
    return this.vm.chapters.length > 0;
  }

  /**
   * 载入一章正文。
   * @param chapterIndex 章节在目录数组里的下标（与 BookChapter.index 同口径，见 ReadBookViewModel.loadChapter）
   */
  async loadChapter(chapterIndex: number): Promise<ReadAloudChapter | null> {
    const chapter: BookChapter | null = this.chapterAt(chapterIndex);
    if (chapter === null) {
      return null;
    }
    // 必须复用阅读页的正文处理链：raw HTML 里的 `<br><br>` 会被 TTS 念成 "BRBR"，
    // 且章内偏移会与页面段落坐标系错位（导致跟读下划线/翻页失准）。
    const content: string = await this.vm.processedContentOfChapter(chapterIndex);
    if (content.length === 0) {
      return null;
    }
    // 多角色：把「哪句归谁」注入成正文标记（读不到分配就原样朗读）
    const config: CastSyntaxConfig | null = this.castSyntax;
    const loader = this.assignmentLoader;
    if (config !== null && (loader !== null || this.castRules.length > 0
      || this.localSpeakers.length > 0 || this.autoCastBinder !== null)) {
      try {
        let rows: ChapterRoleAssignment[] = [];
        if (loader !== null) {
          rows = await loader(chapterIndex);
        }
        // 分配表为空 → 按正则规则即时生成（用户不必先手动分配）
        if (rows.length === 0 && this.castRules.length > 0) {
          rows = assignRolesByRules(content, this.castRules, this.bookScope);
        }
        // 规则也没命中 → 按本书人物档案（姓名/别名）+ 引导语自动识别说话人
        if (rows.length === 0 && this.localSpeakers.length > 0) {
          rows = resolveLocalSpeakers(content, this.localSpeakers);
        }
        // 仍为空 → 免配置自动角色：从正文里挑高频说话人名，按可用音色轮询绑定
        if (rows.length === 0 && this.autoCastBinder !== null) {
          const autoNames: string[] = detectAutoSpeakers(content);
          if (autoNames.length > 0) {
            const specs: SpeakerCharacterSpec[] = [];
            for (let i: number = 0; i < autoNames.length; i++) {
              specs.push(new SpeakerCharacterSpec('auto:' + autoNames[i], autoNames[i], [], ''));
            }
            const autoRows: ChapterRoleAssignment[] = resolveLocalSpeakers(content, specs);
            if (autoRows.length > 0) {
              const autoBindings: CastVoiceBinding[] = this.autoCastBinder(autoNames);
              if (autoBindings.length > 0) {
                rows = autoRows;
                this.autoCastActive = true;
                if (this.autoCastSink !== null) {
                  this.autoCastSink(autoBindings);
                }
              }
            }
          }
        }
        if (rows.length > 0) {
          const injected: CastInjectResult = injectRoleMarkers(content, rows, config);
          if (injected.injected > 0) {
            // 引号内被 SpeechSplitter 切成多段时，把角色标记延续到后续段首，
            // 否则只有引号起点那一段能路由到角色音色、其余段落回落到旁白
            const propagated = propagateRoleMarkers(injected.text, config);
            return new ReadAloudChapter(chapterIndex, this.displayTitle(chapter),
              propagated.inserted > 0 ? propagated.text : injected.text);
          }
        }
      } catch (e) {
        console.warn('[ReadAloud] 注入角色标记失败: ' + `${e}`);
      }
    }
    return new ReadAloudChapter(chapterIndex, this.displayTitle(chapter), content);
  }

  /** 按目录下标取章节（越界返回 null） */
  chapterAt(chapterIndex: number): BookChapter | null {
    const list: BookChapter[] = this.vm.chapters;
    if (chapterIndex < 0 || chapterIndex >= list.length) {
      return null;
    }
    return list[chapterIndex];
  }

  /** 章节展示标题（空标题时退化成「第 N 章」） */
  displayTitle(chapter: BookChapter): string {
    const title: string = chapter.title === null || chapter.title === undefined ? '' : chapter.title.trim();
    if (title.length > 0) {
      return title;
    }
    return '第 ' + `${chapter.index + 1}` + ' 章';
  }

  /** 书名（页面标题栏用） */
  bookName(): string {
    return this.vm.bookName;
  }

  /** 最近一次正文加载错误（空串 = 正常） */
  errorText(): string {
    return this.vm.errorText;
  }
}

/* ══════════════════════════ 监听桥 ══════════════════════════ */

/**
 * `ReadAloudListener` 的桥接实现：把控制器回调转成页面回调。
 *
 * 为什么不用「页面 struct 直接 implements」：ArkUI 的 struct 不能声明 implements，
 * 而且控制器回调发生在异步链里，把 @State 写操作集中在页面的箭头函数里更好排查。
 */
export class PageAloudListener implements ReadAloudListener {
  /** 状态变化（播放/暂停/停止/整本播完）；字段名带 Cb 后缀，避免与接口方法 onError 重名 */
  onStateCb: (state: ReadAloudState) => void = (state: ReadAloudState) => {
  };
  /** 位置变化（换段/换章） */
  onPositionCb: (position: ReadAloudPosition) => void = (position: ReadAloudPosition) => {
  };
  /** 出错（已脱敏的一句话） */
  onErrorCb: (message: string) => void = (message: string) => {
  };
  /** 一章播完（进下一章之前） */
  onChapterEndCb: (chapterIndex: number) => void = (chapterIndex: number) => {
  };

  /**
   * 解绑：把所有回调换成空函数。
   *
   * 页面销毁时必须调 —— 否则会话还在播，回调继续往已销毁页面的 `@State` 上写，
   * 轻则一堆告警、重则崩溃。解绑后会话照常播，只是没人听它的状态了。
   */
  detach(): void {
    this.onStateCb = (state: ReadAloudState): void => {
    };
    this.onPositionCb = (position: ReadAloudPosition): void => {
    };
    this.onErrorCb = (message: string): void => {
    };
    this.onChapterEndCb = (chapterIndex: number): void => {
    };
  }

  onStateChanged(state: ReadAloudState): void {
    this.onStateCb(state);
  }

  onPositionChanged(position: ReadAloudPosition): void {
    this.onPositionCb(position);
  }

  onError(message: string): void {
    this.onErrorCb(message);
  }

  onChapterFinished(chapterIndex: number): void {
    this.onChapterEndCb(chapterIndex);
  }
}

/**
 * 脱敏桥：控制器 → 页面 的最后一道过滤。
 *
 * 为什么放在这里而不是页面里：控制器抛上来的错误已经带了「引擎名 + 状态码」，
 * 但 `TtsEngineError.detail` 里可能夹着响应片段（base64、正文回显），
 * url 模板类源还会把整段正文拼进 url。把脱敏钉在**会话层**，
 * 任何页面拿到 `onError` 都已经是能贴日志/截图的样子；
 * 而且这一段是普通 class，能被 test/readaloud_store_test.js 断言到。
 */
export class SanitizedAloudListener implements ReadAloudListener {
  private inner: PageAloudListener;
  /** 取当前引擎配置（脱敏要用它的 apiKey 做整串替换） */
  private configOf: () => TtsEngineConfig | null;
  /** 倍速来源（由会话注入；不注入按 1.0，避免为了读倍速引入循环依赖） */
  private speedProvider: () => number;
  /** 当前章下标来源（同样靠注入，避免循环依赖） */
  private chapterProvider: () => number;
  /** 当前播放位置（毫秒）来源 —— 系统卡片进度条要用 */
  private positionProvider: () => number;

  constructor(inner: PageAloudListener, configOf: () => TtsEngineConfig | null,
    speedProvider?: () => number, chapterProvider?: () => number,
    positionProvider?: () => number, bookNameProvider?: () => string,
    durationProvider?: () => number, assetIdProvider?: () => string) {
    this.inner = inner;
    this.configOf = configOf;
    this.speedProvider = speedProvider === undefined ? (): number => 1.0 : speedProvider;
    this.chapterProvider = chapterProvider === undefined ? (): number => -1 : chapterProvider;
    this.positionProvider = positionProvider === undefined ? (): number => 0 : positionProvider;
    this.bookNameProvider = bookNameProvider === undefined ? (): string => '' : bookNameProvider;
    this.durationProvider = durationProvider === undefined ? (): number => 0 : durationProvider;
    this.assetIdProvider = assetIdProvider === undefined
      ? (): string => 'legado-unknown-book' : assetIdProvider;
  }

  onStateChanged(state: ReadAloudState): void {
    this.inner.onStateCb(state);
    // 状态同时推给系统媒体会话（顶部实况窗 / 锁屏卡片）。
    //
    // 不能只靠页面推：朗读是后台播放，用户回书架后播放页已销毁，
    // 那时暂停/继续就没人通知系统了 —— 卡片上的按键会一直停在旧状态
    // （暂停了却还显示暂停键），看着像「按钮没生效」。
    const mapped: MediaPlaybackState = state === ReadAloudState.PLAYING
      ? MediaPlaybackState.PLAYING
      : (state === ReadAloudState.PAUSED ? MediaPlaybackState.PAUSED : MediaPlaybackState.STOPPED);
    // 记下来：位置变化时（onPositionChanged）要用同一个状态去推 elapsedTime，
    // 否则会拿默认的 PAUSED 把正在播的状态盖掉。
    this.mappedState = mapped;
    // activeItemId = 当前章在队列里的下标，系统据此知道「上一章/下一章」往哪跳
    MediaSessionBridge.shared()
      .setState(mapped, this.positionProvider(), this.speedOf(), this.chapterOf()).catch((): void => {
      // 系统侧失败不影响朗读本身
    });
  }

  /**
   * 会话层推元数据要用的三个值。
   *
   * 用基础类型 provider 而不是 `() => ReadAloudSession`：这个类定义在
   * `ReadAloudSession` 之前，引用后者是前向引用，ArkTS 编译器不认
   * （报 No overload matches this call）。
   */
  private bookNameProvider: () => string;
  private durationProvider: () => number;
  private assetIdProvider: () => string;
  /** 上次推给系统的章节标题（判重） */
  private lastChapterTitle: string = '';
  /** 最近一次映射出的播放状态（位置推送时复用） */
  private mappedState: MediaPlaybackState = MediaPlaybackState.PAUSED;

  /** 内部监听器当前映射出的播放状态（供位置推送复用） */
  private stateOfInner(): MediaPlaybackState {
    return this.mappedState;
  }

  /** 当前章下标（未注入返回 -1，调用方据此跳过 activeItemId） */
  private chapterOf(): number {
    return this.chapterProvider();
  }

  /** 倍速（未注入或取值异常时退回 1.0） */
  private speedOf(): number {
    const speed: number = this.speedProvider();
    return speed > 0 ? speed : 1.0;
  }

  onPositionChanged(position: ReadAloudPosition): void {
    this.inner.onPositionCb(position);
    // 章节变了就更新系统卡片的标题。
    //
    // 不能只靠页面推：朗读在后台跑，用户回书架后播放页已销毁，那时切章
    // （自动播下一章、或按实况窗的下一章）卡片标题会一直停在旧章节名。
    // 位置变了就推一次播放状态 —— `position.elapsedTime` + `updateTime` 是
    // 系统据以推算「当前时间」的唯一依据。只在状态切换时推的话，卡片上的
    // 时间会一直停在起播那一刻。
    if (position.isValid()) {
      MediaSessionBridge.shared()
        .setState(this.stateOfInner(), this.positionProvider(), this.speedOf(), this.chapterOf())
        .catch((): void => {
        });
    }
    if (position.chapterIndex >= 0 && position.chapterTitle !== this.lastChapterTitle) {
      this.lastChapterTitle = position.chapterTitle;
      const book: string = this.bookNameProvider();
      const durationMs: number = this.durationProvider();
      const assetId: string = this.assetIdProvider();
      MediaSessionBridge.shared()
        .setMetadata(assetId, book, position.chapterTitle, null, durationMs)
        .catch((): void => {
        });
      MediaSessionBridge.shared().updateDuration(durationMs);
    }
  }

  onError(message: string): void {
    this.inner.onErrorCb(TtsEngineStore.sanitize(message, this.configOf()));
  }

  onChapterFinished(chapterIndex: number): void {
    this.inner.onChapterEndCb(chapterIndex);
  }
}

/**
 * 快进/快退的放大系数。
 *
 * 系统卡片的快进快退固定按 15 秒算，但朗读的段平均只有 3 秒左右，15 秒只
 * 对应 4-5 句 —— 小说跳几句等于没跳。放 4 倍后一次约 60 秒、20 段上下，
 * 听感上才是一次真正的"往前拨"。
 */
const SKIP_SCALE: number = 4;

/** 快进/快退至少跨这么多段（章很短时也要看得出变化） */
const MIN_SKIP_SEGMENTS: number = 6;

/**
 * 中文 TTS 正常语速下每秒朗读的字数。
 *
 * 用来把「字数」换算成「时长」给系统媒体卡片。取 4.5 是普通话听感的常用
 * 基准（约 270 字/分钟）；实际引擎会有偏差，但进度条不需要精确到秒。
 */
const BASE_CHARS_PER_SEC: number = 4.5;

/* ══════════════════════════ 会话 ══════════════════════════ */

/**
 * 一次朗读会话：一本书 + 一个引擎 + 一个播放器。
 *
 * 生命周期（页面负责调）：
 * ```typescript
 * const session = new ReadAloudSession(listener);
 * await session.openBook(bookUrl);          // 打开书（目录 + 上次阅读章）
 * await session.start(engine, ch, seg, speed, voice);
 * ...
 * await session.release();                  // onDisappear：停播 + 释放播放器
 * ```
 */
/**
 * 朗读模式摘要（朗读页首屏状态卡用）：
 * 明确区分「多角色朗读」与「单引擎朗读」，以及旁白音色池轮换。
 */
export class ReadAloudVoiceMode {
  /** 是否启用多角色朗读（开关打开且配置了角色绑定 / 正则规则 / 人物档案任一） */
  multiRole: boolean = false;
  /** 是否启用旁白音色池轮换 */
  rotation: boolean = false;
  /** 多角色朗读开关是否打开（与是否已配置无关，供 UI 开关回显） */
  multiRoleOn: boolean = true;
  /** 是否已配置多角色内容（绑定 / 规则 / 人物档案任一） */
  configured: boolean = false;
  /** 模式短标签 */
  modeLabel: string = '单引擎朗读';
  /** 角色绑定数 */
  bindingCount: number = 0;
  /** 正则规则数 */
  ruleCount: number = 0;
  /** 本地人物档案数 */
  speakerCount: number = 0;
  /** 是否启用免配置自动角色配音（按正文自动识别角色并分配音色） */
  autoCast: boolean = false;
  /** 音色池轮换成员数 */
  rotationCount: number = 0;
  /** 一行可读摘要 */
  summary: string = '';
}

export class ReadAloudSession {
  private vm: ReadBookViewModel = new ReadBookViewModel();
  private chapterSource: ReaderChapterSource;
  private sink: AvPlayerSink;
  /** 是否已经 release 过（release 之后一切操作都无意义） */
  private released: boolean = false;
  private controller: ReadAloudController | null = null;
  private listener: PageAloudListener;
  private cache: SpeechCache | null = null;
  /** 多角色识别符号配置（null = 无配置，原样朗读） */
  private castSyntax: CastSyntaxConfig | null = null;
  /** 角色 → 音色 绑定（来自 cast_characters；空 = 全部用配置音色） */
  private castBindings: CastVoiceBinding[] = [];
  /** 是否存在用户显式配置的角色绑定（有则关闭免配置自动配音） */
  private explicitCastBindings: boolean = false;
  /** 当前 castBindings 是否由正文自动识别生成 */
  private autoCastBindingsActive: boolean = false;
  /**
   * 多角色朗读总开关（朗读页开关，默认开）。
   * 关闭 = 单引擎朗读：整条按段路由短路（角色绑定 / 正则规则 / 人物档案 / 旁白音色池轮换 /
   * 音效预设全部不参与），所有段落用当前引擎与所选音色。
   * 注意：旁白轮换音色可能属于其他引擎，不能只跳过角色绑定保留轮换，否则仍会换音色/换引擎。
   */
  private multiRoleEnabled: boolean = true;
  /** 音色目录（read_aloud_voices）：voiceId → 引擎种类/引擎 id/speakerId 的权威来源 */
  private voiceCatalog: ReadAloudSpeech[] = [];
  private voiceById: Map<string, ReadAloudSpeech> = new Map<string, ReadAloudSpeech>();
  /** 旁白/未知角色的兜底音色 id（来自 book_voice_bindings） */
  private fallbackVoiceIds: string[] = [];
  /** 音色池轮换：启用成员的音色 id 列表（只作用于旁白段） */
  private rotationVoiceIds: string[] = [];
  /** 音效预设目录（按角色/规则引用的预设名解析音高与语速） */
  private effectPresets: VoiceEffectPreset[] = [];
  /** 分配来源（与 setCastSyntax 的先后顺序无关，两个都齐了才注入） */
  private pendingAssignmentLoader: ((chapterIndex: number) => Promise<ChapterRoleAssignment[]>) | null = null;

  private bookUrl: string = '';
  private engine: TtsEngineConfig | null = null;
  private voice: string = '';
  private speed: number = 1.0;
  private lastErrorText: string = '';
  /** 段内播放进度 0..1（页面画细进度条用） */
  private audioRatio: number = 0;

  /** 页面可挂：段内进度变化 */
  onAudioProgress: (ratio: number) => void = (ratio: number) => {
  };

  /**
   * 页面可挂：朗读位置变化（用于落盘）。
   *
   * 为什么放在会话里定时推、而不是等页面来取：朗读会在后台继续，页面可能
   * 早就没了（返回书籍 / 切到别的 app）。存盘不能依赖页面存活。
   */
  progressSink: ((chapterIndex: number, charOffset: number, chapterTitle: string) => void) | null = null;
  private progressTimer: number = -1;
  private persistedChapter: number = -1;
  private persistedOffset: number = -1;

  /**
   * @param listener 页面回调桥
   * @param sink 播放器；不传就用真机实现 `AvPlayerSink`。
   *        留这个参数是为了让装配流程本身可测：Node 里传一个假播放器
   *        就能跑完「开始 → 播完 → 下一段 → 暂停 → 恢复」整条链路，
   *        不必依赖 MediaKit（见 test/readaloud_store_test.js [K]）。
   */
  constructor(listener: PageAloudListener, sink?: AvPlayerSink) {
    this.listener = listener;
    this.sink = sink === undefined ? new AvPlayerSink() : sink;
    this.chapterSource = new ReaderChapterSource(this.vm);
    this.chapterSource.setAutoCast(
      (names: string[]): CastVoiceBinding[] => this.assignAutoCastBindings(names),
      (bindings: CastVoiceBinding[]): void => this.applyAutoCastBindings(bindings));
    this.sink.setProgressListener((playedMs: number, durationMs: number): void => {
      const ratio: number = ReadAloudController.progressRatioOf(playedMs, durationMs);
      this.audioRatio = ratio;
      this.onAudioProgress(ratio);
      const ctrl: ReadAloudController | null = this.controller;
      if (ctrl !== null) {
        // 70% 预取由控制器自己判定，这里只负责把进度喂进去
        ctrl.reportProgress(ratio);
      }
    });
  }

  /* ── 查询 ── */

  getController(): ReadAloudController | null {
    return this.controller;
  }

  getChapterSource(): ReaderChapterSource {
    return this.chapterSource;
  }

  getSink(): AvPlayerSink {
    return this.sink;
  }

  state(): ReadAloudState {
    return this.controller === null ? ReadAloudState.IDLE : this.controller.getState();
  }

  /** 是否整本播完（自然结束，不是用户停止） */
  hasFinished(): boolean {
    return this.controller === null ? false : this.controller.hasFinished();
  }

  position(): ReadAloudPosition {
    if (this.controller === null) {
      return new ReadAloudPosition();
    }
    return this.controller.getPosition();
  }

  /** 当前章的段落（切句结果；空数组 = 还没开始或章空） */
  segments(): SpeechSegment[] {
    return this.controller === null ? [] : this.controller.getSegments();
  }

  /** 段总数 */
  segmentCount(): number {
    return this.segments().length;
  }

  /** 当前段下标（-1 = 没有） */
  currentIndex(): number {
    const position: ReadAloudPosition = this.position();
    return position.isValid() ? position.segmentIndex : -1;
  }

  /**
   * 当前朗读所在章节索引（-1 = 还没开始/无有效位置）
   *
   * 阅读页从播放页返回时要用它把显示位置对齐到朗读进度。
   */
  currentChapterIndex(): number {
    const position: ReadAloudPosition = this.position();
    return position.isValid() ? position.chapterIndex : -1;
  }

  /**
   * 当前朗读在**章内的字符偏移**（与阅读页 `paragraphs.join('\n')` 同一坐标系）。
   *
   * 段索引要换算成字符偏移才能和阅读页的位置比较 —— 阅读页只知道字符偏移，
   * 段是朗读侧切句的产物，两边唯一的公共坐标就是章内字符数。
   */
  /**
   * 当前章总字数。
   *
   * 取最后一段的 `end` 而不是把各段 text 长度相加：段是章节正文的连续切片
   * （`text === content.substring(start, end)`），末段的 end 就是全文字数，
   * 相加反而会把段间空白重复计入。
   */
  chapterCharCount(): number {
    const segs: SpeechSegment[] = this.segments();
    if (segs.length === 0) {
      return 0;
    }
    return segs[segs.length - 1].end;
  }

  /**
   * 估算本章总时长（毫秒）。
   *
   * 系统媒体卡片没有「时长」这个概念可直接填，靠字数 ÷ 每秒字数换算。
   * 中文 TTS 正常语速实测约 4.5 字/秒，再乘当前倍速。
   * 是**估算**：不同引擎、不同标点停顿会有出入，但用来画进度条够用。
   */
  estimatedDurationMs(): number {
    const chars: number = this.chapterCharCount();
    const cps: number = BASE_CHARS_PER_SEC * this.speedFactor();
    return chars > 0 ? Math.round(chars / cps * 1000) : 0;
  }

  /** 估算当前播放位置（毫秒）：已念字数 ÷ 每秒字数 */
  estimatedPositionMs(): number {
    const offset: number = this.currentCharOffset();
    if (offset <= 0) {
      return 0;
    }
    const cps: number = BASE_CHARS_PER_SEC * this.speedFactor();
    return Math.round(offset / cps * 1000);
  }

  /**
   * 按秒数折算成「跳几段」。
   *
   * 系统的快进/快退是**按秒**的（回调固定带 `time=15`），而朗读的天然粒度
   * 是段。用本章的平均段长换算：一次 15 秒大约跨 5-8 段，肉眼才看得出变化
   * —— 只挪一段的话体感等于没反应。
   */
  segmentsForSeconds(seconds: number): number {
    const segCount: number = this.segmentCount();
    if (segCount <= 0) {
      return 1;
    }
    const totalMs: number = this.estimatedDurationMs();
    if (totalMs <= 0) {
      return 1;
    }
    // 系统给的 15 秒直接换算只有 4-5 段（章内每段约 3 秒），小说里就是两三句
    // 话，跳过去上下文还连着，听感上等于没跳。乘一个放大系数，让一次快进
    // 覆盖约一章的 1/10，才明显听得出位置变了。
    const perSegMs: number = totalMs / segCount;
    const raw: number = ((seconds * SKIP_SCALE) * 1000) / perSegMs;
    const steps: number = Math.round(raw);
    if (steps < MIN_SKIP_SEGMENTS) {
      return MIN_SKIP_SEGMENTS;
    }
    return steps;
  }

  /** 倍速（异常值退回 1.0，避免除零） */
  private speedFactor(): number {
    const speed: number = this.currentSpeed();
    return speed > 0.1 ? speed : 1.0;
  }

  currentCharOffset(): number {
    const position: ReadAloudPosition = this.position();
    if (!position.isValid()) {
      return -1;
    }
    const segs: SpeechSegment[] = this.segments();
    const idx: number = position.segmentIndex;
    if (idx < 0 || idx >= segs.length) {
      return -1;
    }
    return segs[idx].start;
  }

  /** 当前段文本 */
  currentText(): string {
    return this.position().text;
  }

  /** 段内进度 0..1 */
  audioProgress(): number {
    return this.audioRatio;
  }

  /** 是否正在播 */
  isPlaying(): boolean {
    return this.state() === ReadAloudState.PLAYING;
  }

  /** 音色 */
  currentVoice(): string {
    return this.voice;
  }

  /** 倍速 */
  currentSpeed(): number {
    return this.speed;
  }

  /** 最近一次错误（空串 = 正常） */
  lastError(): string {
    if (this.lastErrorText.length > 0) {
      return this.lastErrorText;
    }
    const fromSink: string = this.sink.lastError();
    if (fromSink.length > 0) {
      return TtsEngineStore.sanitize(fromSink, this.engine);
    }
    return '';
  }

  /** 最近一次业务错误清理（成功推进后调用） */
  clearError(): void {
    this.lastErrorText = '';
  }

  /* ── 打开书 ── */

  /**
   * 打开书：读设置 + 书信息 + 目录 + 上次阅读章（正文由章节来源按需加载，这里不等）。
   * @returns 是否成功（失败原因在 lastError）
   */
  async openBook(bookUrl: string): Promise<boolean> {
    this.bookUrl = bookUrl;
    if (bookUrl.length === 0) {
      this.lastErrorText = '缺少书籍地址，无法朗读';
      return false;
    }
    try {
      const ok: boolean = await this.vm.openBook(bookUrl);
      if (!ok) {
        this.lastErrorText = this.vm.errorText.length > 0 ? this.vm.errorText : '打开书籍失败';
        return false;
      }
      if (!this.chapterSource.isReady()) {
        this.lastErrorText = '目录为空，无法朗读';
        return false;
      }
      this.lastErrorText = '';
      return true;
    } catch (raw) {
      this.lastErrorText = '打开书籍失败：' + TtsEngineStore.reasonOf(raw);
      return false;
    }
  }

  /** ViewModel 记住的当前章（openBook 之后有效） */
  rememberedChapterIndex(): number {
    return this.vm.chapterIndex;
  }

  /* ── 开始 / 控制 ── */

  /**
   * 开始朗读。
   * @param engine 引擎配置（决定合成与缓存 key）
   * @param chapterIndex 起始章（<0 用 ViewModel 记住的章）
   * @param segmentIndex 起始段（0 = 章首）
   */
  async start(engine: TtsEngineConfig, chapterIndex: number, segmentIndex: number,
    speed: number, voice: string): Promise<boolean> {
    if (!this.chapterSource.isReady()) {
      this.lastErrorText = '目录为空，无法朗读';
      return false;
    }
    this.engine = engine;
    this.speed = speed;
    this.voice = voice.length > 0 ? voice : engine.defaultVoice();
    const ctrl: ReadAloudController = this.ensureController(engine);
    ctrl.setConfig(this.buildConfig(engine));
    const from: number = chapterIndex >= 0 ? chapterIndex : this.rememberedChapterIndex();
    try {
      const ok: boolean = await ctrl.start(from, segmentIndex);
      this.lastErrorText = ok ? '' : this.describeControllerError(ctrl, '没有可朗读的正文');
      return ok;
    } catch (raw) {
      this.lastErrorText = TtsEngineStore.describeError(raw, engine);
      return false;
    }
  }

  /**
   * 从**章内字符偏移**开始朗读（阅读页用这个，而不是 start(…, 0, …)）。
   *
   * 为什么要单独一个入口：段索引要等章节加载 + 切句之后才知道，
   * 调用方在加载前算不出来，旧代码只能传 0 —— 于是「点朗读总是从章节开头开始」。
   */
  async startAt(engine: TtsEngineConfig, chapterIndex: number, charOffset: number,
    speed: number, voice: string): Promise<boolean> {
    if (!this.chapterSource.isReady()) {
      this.lastErrorText = '目录为空，无法朗读';
      return false;
    }
    this.engine = engine;
    this.speed = speed;
    this.voice = voice.length > 0 ? voice : engine.defaultVoice();
    const ctrl: ReadAloudController = this.ensureController(engine);
    ctrl.setConfig(this.buildConfig(engine));
    const from: number = chapterIndex >= 0 ? chapterIndex : this.rememberedChapterIndex();
    try {
      const ok: boolean = await ctrl.startAt(from, charOffset);
      this.lastErrorText = ok ? '' : this.describeControllerError(ctrl, '没有可朗读的正文');
      return ok;
    } catch (raw) {
      this.lastErrorText = TtsEngineStore.describeError(raw, engine);
      return false;
    }
  }

  /** 暂停（位置保留；恢复时从当前段开头重放，见 handoff §5 的暂停语义） */
  pause(): void {
    if (this.controller !== null) {
      this.controller.pause();
    }
  }

  /** 停止（位置保留） */
  stop(): void {
    if (this.controller !== null) {
      this.controller.stop();
    }
  }

  /** 从当前位置恢复 */
  async resume(): Promise<boolean> {
    const ctrl: ReadAloudController | null = this.controller;
    if (ctrl === null) {
      return false;
    }
    try {
      const ok: boolean = await ctrl.resume();
      if (!ok) {
        this.lastErrorText = this.describeControllerError(ctrl, '恢复播放失败');
      } else {
        this.lastErrorText = '';
      }
      return ok;
    } catch (raw) {
      this.lastErrorText = TtsEngineStore.describeError(raw, this.engine);
      return false;
    }
  }

  /** 播放/暂停切换（页面大按钮） */
  async toggle(): Promise<boolean> {
    const state: ReadAloudState = this.state();
    if (state === ReadAloudState.PLAYING) {
      this.pause();
      return true;
    }
    if (this.controller !== null && this.segments().length > 0 && !this.hasFinished()) {
      return await this.resume();
    }
    // 还没开始过 / 整本播完：用现有引擎重新开始
    const engine: TtsEngineConfig | null = this.engine;
    if (engine === null) {
      this.lastErrorText = '还没有选择朗读引擎';
      return false;
    }
    const position: ReadAloudPosition = this.position();
    const chapter: number = position.isValid() ? position.chapterIndex : -1;
    const segment: number = position.isValid() ? position.segmentIndex : 0;
    return await this.start(engine, chapter, segment, this.speed, this.voice);
  }

  /** 下一段（跨章） */
  async next(): Promise<boolean> {
    const ctrl: ReadAloudController | null = this.controller;
    if (ctrl === null) {
      return false;
    }
    try {
      const ok: boolean = await ctrl.next();
      if (!ok && this.hasFinished()) {
        this.lastErrorText = '';
        return false;
      }
      if (!ok) {
        this.lastErrorText = this.describeControllerError(ctrl, '已经是最后一段');
      }
      return ok;
    } catch (raw) {
      this.lastErrorText = TtsEngineStore.describeError(raw, this.engine);
      return false;
    }
  }

  /**
   * 上/下一章。
   *
   * 切章必须重新 `start`：`start` 本来就用 chapterIndex 定位，复用它比在会话里
   * 再维护一套游标状态更不容易出偏差。
   *
   * 之所以放在会话上而不是播放页：实况窗的上一首/下一首在**后台**按，那时
   * 播放页可能已经销毁了，页面上的 `switchChapter` 根本调不到。
   *
   * engine / speed / voice 全部沿用会话里已有的值，不回头问页面要。
   */
  async switchChapter(delta: number): Promise<boolean> {
    const current: number = this.currentChapterIndex();
    if (current < 0) {
      return false;
    }
    const total: number = this.chapterSource.chapterCount();
    const target: number = current + delta;
    if (target < 0) {
      this.lastErrorText = '已经是第一章';
      return false;
    }
    if (total > 0 && target >= total) {
      this.lastErrorText = '已经是最后一章';
      return false;
    }
    // 用会话自己存的引擎：start() 时就记下来了，不需要回头问页面/监听器
    const engine: TtsEngineConfig | null = this.engine;
    if (engine === null) {
      this.lastErrorText = '没有可用的朗读引擎';
      return false;
    }
    // 新章节从第一段开始，不复用原段下标
    this.stop();
    return await this.start(engine, target, 0, this.speed, this.voice);
  }

  /** 上一段（本章第一段时跳上一章末尾） */
  async previous(): Promise<boolean> {
    const ctrl: ReadAloudController | null = this.controller;
    if (ctrl === null) {
      return false;
    }
    try {
      const ok: boolean = await ctrl.previous();
      if (!ok) {
        this.lastErrorText = this.describeControllerError(ctrl, '已经是第一段');
      }
      return ok;
    } catch (raw) {
      this.lastErrorText = TtsEngineStore.describeError(raw, this.engine);
      return false;
    }
  }

  /** 跳到本章某段 */
  async seekToSegment(segmentIndex: number): Promise<boolean> {
    const ctrl: ReadAloudController | null = this.controller;
    if (ctrl === null) {
      return false;
    }
    try {
      return await ctrl.seekToSegment(segmentIndex);
    } catch (raw) {
      this.lastErrorText = TtsEngineStore.describeError(raw, this.engine);
      return false;
    }
  }

  /** 跳到章内某个字符偏移处（手动翻页时把朗读拽到新页首行） */
  async seekToOffset(charOffset: number): Promise<boolean> {
    const ctrl: ReadAloudController | null = this.controller;
    if (ctrl === null) {
      return false;
    }
    try {
      return await ctrl.seekToOffset(charOffset);
    } catch (raw) {
      this.lastErrorText = TtsEngineStore.describeError(raw, this.engine);
      return false;
    }
  }

  /** 运行中改倍速（对**下一段**生效；当前段的音频已按旧倍速合成） */
  setSpeed(speed: number): void {
    this.speed = speed;
    const ctrl: ReadAloudController | null = this.controller;
    if (ctrl === null) {
      return;
    }
    const config: ReadAloudControllerConfig = ctrl.getConfig();
    config.speed = speed;
    ctrl.setConfig(config);
  }

  /** 运行中改音量（交给播放器，立即生效） */
  setVolume(volume: number): void {
    this.sink.setVolume(volume);
  }

  /**
   * 换引擎。
   * 换引擎 = 换音色来源 = 换缓存 key，所以正在进行的那一段必须重新合成；
   * 这里按「保持当前位置重开」处理，用户听到的是无缝换声（代价是一次新的合成请求）。
   */
  async switchEngine(engine: TtsEngineConfig, voice: string): Promise<boolean> {
    const previous: TtsEngineConfig | null = this.engine;
    this.engine = engine;
    this.voice = voice.length > 0 ? voice : engine.defaultVoice();
    const ctrl: ReadAloudController | null = this.controller;
    if (ctrl === null) {
      return false;
    }
    if (previous !== null && previous.engineKey === engine.engineKey
      && previous.defaultVoice() === this.voice) {
      return true;
    }
    const config: ReadAloudControllerConfig = this.buildConfig(engine);
    ctrl.setConfig(config);
    // 系统引擎是全应用共享的单例：把这条配置选中的音色同步过去，
    // 否则切了音色仍用默认 13（配置在 Store 里，引擎实例不知道）
    if (engine.kind === TtsEngineKind.SYSTEM) {
      SystemTtsEngine.shared().setPerson(engine.person);
    }
    ctrl.setEngine(TtsEngineStore.shared().createEngine(engine));
    const position: ReadAloudPosition = this.position();
    if (!position.isValid()) {
      return true;
    }
    if (this.state() === ReadAloudState.PLAYING) {
      return await this.start(engine, position.chapterIndex, position.segmentIndex, this.speed, this.voice);
    }
    return true;
  }

  /**
   * 按当前位置重开当前段。
   * 多角色开关切换后调用：换路由 = 换引擎/音色 = 换缓存 key，
   * 正在播的那一段必须重新合成才能立刻听到新模式；未在播放时不动，
   * 下次起播自然按新配置走。
   */
  async restartCurrentSegment(): Promise<boolean> {
    if (this.state() !== ReadAloudState.PLAYING) {
      return false;
    }
    const engine: TtsEngineConfig | null = this.engine;
    if (engine === null) {
      return false;
    }
    const position: ReadAloudPosition = this.position();
    if (!position.isValid()) {
      return false;
    }
    return await this.start(engine, position.chapterIndex, position.segmentIndex, this.speed, this.voice);
  }

  /** 页面临走：停播 + 释放播放器 + 清缓存引用 */
  /**
   * 换一个页面回调桥。
   *
   * 会话是全局存活的，而 listener 是**页面私有**的（`new PageAloudListener()`
   * 每个页面实例一个）。页面销毁时 `detach()` 会把旧 listener 的回调清空，
   * 但会话内部仍持有那个已经清空的引用 —— 于是重进播放页后，播放进度、段号、
   * 播放状态统统不会再刷新到界面上（用户看到的就是「段不跟着播放变化」）。
   *
   * 接管一个已有会话时必须调这个，把回调重新指到新页面。
   * 控制器侧还包了一层 SanitizedAloudListener，所以两处都要换。
   */
  rebindListener(listener: PageAloudListener): void {
    this.listener = listener;
    const ctrl: ReadAloudController | null = this.controller;
    if (ctrl !== null) {
      ctrl.setListener(new SanitizedAloudListener(listener, (): TtsEngineConfig | null => {
        return this.engine;
      }, (): number => this.currentSpeed(), (): number => this.currentChapterIndex(),
      (): number => this.estimatedPositionMs(),
      (): string => this.vm.bookName, (): number => this.estimatedDurationMs(),
      (): string => this.bookUrl.length > 0 ? this.bookUrl : 'legado-unknown-book'));
    }
  }

  /** 是否已释放（供全局持有者判断「这个会话还能不能用」） */
  isReleased(): boolean {
    return this.released;
  }

  /** 开始定时落盘（start/startAt 之后调用；重复调用无副作用） */
  private startProgressPersist(): void {
    if (this.progressTimer >= 0) {
      return;
    }
    this.progressTimer = setInterval((): void => {
      this.flushProgress().catch((): void => {
      });
    }, 3000);
  }

  /**
   * 把当前位置落盘，并通知页面（位置没变则不做事，避免每 3 秒白写一次库）。
   *
   * 落盘由**会话自己**完成，不走页面回调：朗读在后台继续时页面可能早就销毁了
   * （返回书籍、切到别的 app），存盘不能依赖页面存活。
   * `progressSink` 只用于页面侧联动（比如阅读页跟着翻页）。
   */
  private async flushProgress(): Promise<void> {
    const chapter: number = this.currentChapterIndex();
    const offset: number = this.currentCharOffset();
    if (chapter < 0 || offset < 0) {
      return;
    }
    if (chapter === this.persistedChapter && offset === this.persistedOffset) {
      return;
    }
    this.persistedChapter = chapter;
    this.persistedOffset = offset;
    const title: string = this.position().chapterTitle;
    const sink: ((chapterIndex: number, charOffset: number, chapterTitle: string) => void) | null =
      this.progressSink;
    if (sink !== null) {
      sink(chapter, offset, title);
    }
    // 返回 Promise：换书时要「旧书存完再开新书」，调用方需要能等它
    await this.persistProgress(chapter, offset, title);
  }

  /**
   * 写库。走 BookDao 而不是 ViewModel：ViewModel 是页面级对象，页面销毁后
   * 它未必还能用，而后台播放恰恰是页面已经不在的时候。
   */
  private async persistProgress(chapter: number, offset: number, title: string): Promise<void> {
    const url: string = this.bookUrl;
    if (url.length === 0) {
      return;
    }
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      await new BookDao(store).upReadAloudProgress(url, chapter, offset, title, Date.now());
    } catch (raw) {
      // 存盘失败不该打断朗读，但必须留痕，否则「进度不保存」无从排查
      console.warn('[Aloud] 朗读进度保存失败 ' + url + ': ' + `${raw}`);
    }
  }

  private stopProgressPersist(): void {
    if (this.progressTimer >= 0) {
      clearInterval(this.progressTimer);
      this.progressTimer = -1;
    }
  }

  async release(): Promise<void> {
    if (this.released) {
      return;
    }
    this.released = true;
    // 释放前把最后位置存完（await）—— 换书场景依赖这一点：
    // 必须先确认旧书进度落盘，才允许新书开始播
    await this.flushProgress();
    this.stopProgressPersist();
    const ctrl: ReadAloudController | null = this.controller;
    if (ctrl !== null) {
      ctrl.stop();
      // 断开回调：页面销毁后控制器仍可能收到在飞请求的结果
      ctrl.setListener(new NoopReadAloudListener());
    }
    this.controller = null;
    this.cache = null;
    await this.sink.release();
  }

  /* ── 内部 ── */

  /** 首次使用时建控制器（把 sink / engine / 章节来源 / 缓存按 handoff §2 装配） */
  private ensureController(engine: TtsEngineConfig): ReadAloudController {
    const exists: ReadAloudController | null = this.controller;
    if (exists !== null) {
      return exists;
    }
    this.cache = ReadAloudSession.createCache();
    const tts = TtsEngineStore.shared().createEngine(engine);
    const ctrl: ReadAloudController = new ReadAloudController(this.sink, tts, this.chapterSource,
      this.cache === null ? undefined : this.cache);
    ctrl.setListener(new SanitizedAloudListener(this.listener, (): TtsEngineConfig | null => {
      return this.engine;
    }, (): number => this.currentSpeed(), (): number => this.currentChapterIndex(),
      (): number => this.estimatedPositionMs(),
      (): string => this.vm.bookName, (): number => this.estimatedDurationMs(),
      (): string => this.bookUrl.length > 0 ? this.bookUrl : 'legado-unknown-book'));
    // 正文里的角色标记（默认 <<张三（男青年）>>）不念出来：剥掉再送 TTS
    ctrl.setSpeakText((raw: string): string => this.speakText(raw));
    // 多角色：按标记里的角色/声音池取音色（没绑定就回落到配置音色）
    ctrl.setSpeakVoice((raw: string): string => this.voiceFor(raw));
    // 多角色引擎路由：按角色绑定的音色反查所属引擎实例（system / http / cloud_tts）
    // 必须先赋值 controller 再刷新路由，否则 refreshVoiceRouter 看到的是 null 而直接返回
    this.controller = ctrl;
    this.refreshVoiceRouter();
    // 控制器就绪 → 开始定时把位置推给页面落盘（后台播放时页面可能已销毁，
    // 存盘不能依赖页面存活；startProgressPersist 幂等）
    this.startProgressPersist();
    return ctrl;
  }

  /**
   * 去标记：用注入的符号配置剥掉角色标记（未注入则原样返回）。
   * 配置由朗读页在加载 prefs 后通过 setCastSyntax 注入。
   */
  private speakText(raw: string): string {
    const config: CastSyntaxConfig | null = this.castSyntax;
    return config === null ? raw : speakTextOf(config, raw);
  }

  /**
   * 按段取音色：解析标记里的角色/声音池，查绑定表。
   * 没有标记或没绑定 → 返回空串（控制器回落到配置音色）。
   *
   * 这一条是 VoiceRouter 未命中音色目录时的兼容回退（旧数据里 voiceId 可能是手填串）。
   */
  private voiceFor(raw: string): string {
    const config: CastSyntaxConfig | null = this.castSyntax;
    if (!this.multiRoleEnabled || config === null || this.castBindings.length === 0) {
      return '';
    }
    const plan = speakPlanOf(config, raw);
    if (plan.role.length === 0) {
      return '';
    }
    const pick = resolveCastVoice(this.castBindings, plan.role, plan.pool, '');
    return pick.voiceId;
  }

  /* ── 多角色语音路由与引擎切换 ── */

  /** 注入音色目录（read_aloud_voices；空数组 = 按单引擎模式朗读） */
  setVoiceCatalog(voices: ReadAloudSpeech[]): void {
    this.voiceCatalog = voices === null || voices === undefined ? [] : voices;
    this.voiceById.clear();
    for (let i: number = 0; i < this.voiceCatalog.length; i++) {
      const v: ReadAloudSpeech = this.voiceCatalog[i];
      if (v.id.length > 0) {
        this.voiceById.set(v.id, v);
      }
    }
    this.refreshVoiceRouter();
  }

  /** 注入旁白/未知角色的兜底音色 id（按优先级排列） */
  setVoiceFallbacks(voiceIds: string[]): void {
    this.fallbackVoiceIds = voiceIds === null || voiceIds === undefined ? [] : voiceIds;
    this.refreshVoiceRouter();
  }

  /** 注入音色池轮换列表（旁白段按段序号依次取音色；空数组 = 关闭轮换） */
  setVoicePoolRotation(voiceIds: string[]): void {
    this.rotationVoiceIds = voiceIds === null || voiceIds === undefined ? [] : voiceIds;
    this.refreshVoiceRouter();
  }

  /** 注入音效预设目录（角色/规则按预设名取音高与语速） */
  setVoiceEffectPresets(presets: VoiceEffectPreset[]): void {
    this.effectPresets = presets === null || presets === undefined ? [] : presets;
  }

  /** 刷新控制器上的按段路由钩子（目录/绑定/配置任一变化都要重挂） */
  private refreshVoiceRouter(): void {
    const ctrl: ReadAloudController | null = this.controller;
    if (ctrl === null) {
      return;
    }
    if (!this.multiRoleEnabled || this.voiceCatalog.length === 0
      || (this.castBindings.length === 0 && this.fallbackVoiceIds.length === 0
        && this.rotationVoiceIds.length === 0)) {
      ctrl.setVoiceRouter(null);
      return;
    }
    ctrl.setVoiceRouter((raw: string, voice: string,
      segmentIndex?: number): SpeechVoiceChoice | null => {
      return this.routeFor(raw, voice, segmentIndex === undefined ? 0 : segmentIndex);
    });
  }

  /**
   * 按段解析「角色 → 音色 → 引擎」：
   *   1. 用 CastMarkup 的标记解析 + 绑定表取主选音色；
   *      旁白段（无角色标记）以旁白绑定为主选，对标 BuildSpeechPlanUseCase.narrationVoice；
   *   2. 回退链 = 旁白/未知绑定 → 当前配置音色，对标 BuildSpeechPlanUseCase；
   *   3. 用 SpeechVoiceRouter 过滤「可用 + 所属引擎已配置启用」，落到可执行音色；
   *   4. 按目标引擎 key 取 TtsEngine 实例，缓存 key 同步用目标 engineKey 隔离。
   *
   * 目录为空 / 目标引擎不存在 → 返回 null，控制器按当前单引擎朗读，
   * 保证多角色配置出错也绝不阻断基础朗读。
   */
  private routeFor(raw: string, voice: string, segmentIndex: number = 0): SpeechVoiceChoice | null {
    const config: CastSyntaxConfig | null = this.castSyntax;
    if (config === null || this.voiceCatalog.length === 0
      || (this.castBindings.length === 0 && this.fallbackVoiceIds.length === 0
        && this.rotationVoiceIds.length === 0)) {
      return null;
    }
    // 单引擎模式：完全不走按段路由（角色绑定、正则规则、人物档案、旁白轮换、音效预设全部不参与），
    // 控制器直接用当前引擎与所选音色。注意旁白轮换音色可能属于其他引擎，
    // 之前只跳过角色绑定保留轮换，实际仍在换音色/换引擎，所以单引擎必须整条路由短路。
    if (!this.multiRoleEnabled) {
      return null;
    }
    const plan = speakPlanOf(config, raw);
    const pick = plan.role.length > 0
      ? resolveCastVoice(this.castBindings, plan.role, plan.pool, '')
      : null;
    const store: TtsEngineStore = TtsEngineStore.shared();
    const enabledEngines: TtsEngineConfig[] = store.listEnabled();
    if (enabledEngines.length === 0) {
      return null;
    }
    const current: TtsEngineConfig | null = this.engine;
    const defaultRoute: SpeechEngineRoute = current === null
      ? new SpeechEngineRoute(TtsEngineKind.SYSTEM, '', voice)
      : SpeechIdentity.splitEngineKey(current.engineKey);
    defaultRoute.speakerId = voice;

    const configured: ReadAloudSpeech | undefined = voice.length > 0
      ? this.voiceById.get(voice) : undefined;
    let primary: ReadAloudSpeech | null = null;
    let effectName: string = '';
    if (pick !== null && pick.match !== CastVoiceMatch.NONE) {
      primary = this.voiceById.get(pick.voiceId) ?? null;
      effectName = pick.voiceEffect;
    } else if (plan.role.length === 0) {
      // 旁白 / 叙述段：先按音色池轮换，其次旁白绑定，最后当前配置音色
      const rotatedId: string = rotatedVoiceOf(this.rotationVoiceIds, segmentIndex);
      if (rotatedId.length > 0) {
        primary = this.voiceById.get(rotatedId) ?? null;
      }
      if (primary === null && this.fallbackVoiceIds.length > 0) {
        primary = this.voiceById.get(this.fallbackVoiceIds[0]) ?? configured ?? null;
      }
      if (primary === null) {
        primary = configured ?? null;
      }
    }
    const effect = resolveVoiceEffectParams(this.effectPresets, effectName);
    const fallbacks: ReadAloudSpeech[] = [];
    for (let i: number = 0; i < this.fallbackVoiceIds.length; i++) {
      const one: ReadAloudSpeech | undefined = this.voiceById.get(this.fallbackVoiceIds[i]);
      if (one !== undefined && (primary === null || one.id !== primary.id)) {
        fallbacks.push(one);
      }
    }
    if (configured !== undefined && (primary === null || configured.id !== primary.id)) {
      fallbacks.push(configured);
    }
    const routed: RoutedSpeechVoice = SpeechVoiceRouter.route(primary, fallbacks,
      [TtsEngineKind.SYSTEM, TtsEngineKind.HTTP, TtsEngineKind.CLOUD], defaultRoute,
      (v: ReadAloudSpeech): boolean => {
        return ReadAloudSession.isVoiceExecutable(v, enabledEngines);
      });
    const target: TtsEngineConfig | null = ReadAloudSession.engineConfigFor(
      routed.engineKey, enabledEngines);
    if (target === null) {
      return null;
    }
    const choice: SpeechVoiceChoice = new SpeechVoiceChoice();
    choice.engine = store.createEngine(target);
    choice.engineKey = target.engineKey;
    choice.voice = routed.speakerId.length > 0 ? routed.speakerId
      : (voice.length > 0 ? voice : target.defaultVoice());
    choice.voiceId = routed.voice === null
      ? SpeechIdentity.runtimeDefaultId(defaultRoute) : routed.voice.id;
    choice.speakerId = routed.speakerId;
    choice.usedFallback = routed.usedFallback;
    choice.pitch = effect.pitch;
    choice.speedFactor = effect.speedFactor;
    choice.effectTag = effect.tag;
    choice.reverbPreset = effect.reverbPreset;
    choice.metal = effect.metal;
    return choice;
  }

  /** 音色所属引擎是否已配置并启用（对标 SpeechVoiceRouter 的 isExecutable） */
  private static isVoiceExecutable(v: ReadAloudSpeech, engines: TtsEngineConfig[]): boolean {
    const key: string = SpeechIdentity.engineKeyOf(v.engineType, v.engineId);
    for (let i: number = 0; i < engines.length; i++) {
      if (engines[i].engineKey === key) {
        return true;
      }
    }
    return false;
  }

  private static engineConfigFor(engineKey: string,
    engines: TtsEngineConfig[]): TtsEngineConfig | null {
    for (let i: number = 0; i < engines.length; i++) {
      if (engines[i].engineKey === engineKey) {
        return engines[i];
      }
    }
    return null;
  }

  /** 注入人物档案（本地自动识别对话角色，空数组 = 关闭） */
  setLocalSpeakers(characters: SpeakerCharacterSpec[]): void {
    this.chapterSource.setLocalSpeakers(characters);
  }

  /** 注入正则规则（分配表为空时按规则即时生成） */
  setCastRules(rules: CastRuleSpec[], bookScope: string): void {
    this.chapterSource.setCastRules(rules, bookScope);
  }

  /** 注入「哪句归谁」的来源（页面用 DAO 提供） */
  setCastAssignmentLoader(loader: ((chapterIndex: number) => Promise<ChapterRoleAssignment[]>) | null): void {
    this.pendingAssignmentLoader = loader;
    this.chapterSource.setCastInjection(this.castSyntax, loader);
  }

  /** 注入角色→音色绑定（空数组 = 关闭多角色配音） */
  setCastBindings(bindings: CastVoiceBinding[]): void {
    const list: CastVoiceBinding[] = bindings === null || bindings === undefined ? [] : bindings;
    // 页面异步读到显式配置时不要把正文自动识别刚生成的绑定冲掉
    if (list.length === 0 && this.autoCastBindingsActive) {
      return;
    }
    this.explicitCastBindings = list.length > 0;
    this.autoCastBindingsActive = false;
    this.castBindings = list;
    this.refreshVoiceRouter();
  }

  /** 正文自动识别出的角色名 → 依次绑定可用音色 */
  private assignAutoCastBindings(names: string[]): CastVoiceBinding[] {
    const out: CastVoiceBinding[] = [];
    if (!this.multiRoleEnabled || this.voiceCatalog.length === 0 || this.explicitCastBindings) {
      return out;
    }
    // 角色音色优先用非「旁白」类音色，旁白引擎留作叙述段兜底
    const pool: ReadAloudSpeech[] = [];
    const rest: ReadAloudSpeech[] = [];
    for (let i: number = 0; i < this.voiceCatalog.length; i++) {
      const v: ReadAloudSpeech = this.voiceCatalog[i];
      if (v.displayName.indexOf('旁白') >= 0 || v.displayName.toLowerCase().indexOf('narrat') >= 0) {
        rest.push(v);
      } else {
        pool.push(v);
      }
    }
    for (let i: number = 0; i < rest.length; i++) {
      pool.push(rest[i]);
    }
    let voiceIndex: number = 0;
    for (let i: number = 0; i < names.length; i++) {
      const name: string = names[i].trim();
      if (name.length === 0) {
        continue;
      }
      const v: ReadAloudSpeech = pool[voiceIndex % pool.length];
      voiceIndex++;
      out.push(new CastVoiceBinding(name, '', v.id, ''));
    }
    return out;
  }

  /** 自动角色绑定写回会话并刷新按段路由 */
  private applyAutoCastBindings(bindings: CastVoiceBinding[]): void {
    if (bindings.length === 0) {
      return;
    }
    this.autoCastBindingsActive = true;
    this.castBindings = bindings;
    this.refreshVoiceRouter();
  }

  /** 朗读模式开关：开启多角色朗读 / 关闭走单引擎朗读（朗读页开关调用） */
  setMultiRoleEnabled(on: boolean): void {
    const next: boolean = on !== false;
    if (this.multiRoleEnabled === next) {
      return;
    }
    this.multiRoleEnabled = next;
    this.refreshVoiceRouter();
  }

  /** 多角色朗读开关当前是否打开 */
  multiRoleOn(): boolean {
    return this.multiRoleEnabled;
  }

  /** 朗读模式摘要：让 UI 一眼看出多角色 / 单引擎，以及当前生效配置数 */
  voiceMode(): ReadAloudVoiceMode {
    const out: ReadAloudVoiceMode = new ReadAloudVoiceMode();
    out.multiRoleOn = this.multiRoleEnabled;
    out.bindingCount = this.castBindings.length;
    out.ruleCount = this.chapterSource.castRuleCount();
    out.speakerCount = this.chapterSource.localSpeakerCount();
    out.rotationCount = this.rotationVoiceIds.length;
    const explicitCast: boolean = this.explicitCastBindings || out.bindingCount > 0
      || out.ruleCount > 0 || out.speakerCount > 0;
    out.autoCast = this.multiRoleEnabled && !explicitCast
      && this.chapterSource.autoCastReady() && this.voiceCatalog.length > 0;
    out.configured = out.bindingCount > 0 || out.ruleCount > 0 || out.speakerCount > 0
      || out.autoCast;
    out.multiRole = out.multiRoleOn && out.configured;
    out.rotation = out.rotationCount > 0;
    // 只给两态标签：多角色朗读 / 单引擎朗读。音色池轮换仍属单引擎（引擎只有一个、
    // 只是旁白换音色），放进 summary 说明，避免首屏标签出现第三种状态让人误判。
    out.modeLabel = out.multiRole ? '多角色朗读' : '单引擎朗读';
    const parts: string[] = [];
    if (out.multiRole) {
      if (out.autoCast) {
        parts.push(out.bindingCount > 0 ? `自动识别 ${out.bindingCount} 个角色`
          : '自动识别角色配音');
      } else {
        if (out.bindingCount > 0) {
          parts.push(`${out.bindingCount} 个角色绑定`);
        }
        if (out.ruleCount > 0) {
          parts.push(`${out.ruleCount} 条正则规则`);
        }
        if (out.speakerCount > 0) {
          parts.push(`${out.speakerCount} 个人物档案`);
        }
      }
    }
    // 旁白音色池轮换只在多角色开关打开时生效；单引擎模式整条路由短路，不展示避免误导
    if (out.multiRoleOn && out.rotationCount > 0) {
      parts.push(`旁白轮换 ${out.rotationCount} 个音色`);
    }
    out.summary = parts.join(' · ');
    return out;
  }

  /**
   * 把当前章（或指定章）的每一句音频先合成落盘。
   *
   * 复用与播放同一条缓存路径与按段路由（speakText / routeFor），
   * 所以多角色换引擎、去角色标记后的缓存 key 与播放完全一致，
   * 「下载过的章」播放时是真命中缓存。
   * 引擎/缓存任一缺失就返回 null（调用方提示，不静默不动）。
   */
  async downloadChapterAudio(chapterIndex: number,
    onProgress?: (p: ChapterAudioProgress) => void): Promise<AudioDownloadResult | null> {
    const engine: TtsEngineConfig | null = this.engine;
    if (engine === null) {
      this.lastErrorText = '还没有选择朗读引擎';
      return null;
    }
    const cache: SpeechCache | null = this.cache !== null ? this.cache : ReadAloudSession.createCache();
    if (cache === null) {
      this.lastErrorText = '音频缓存不可用（磁盘目录创建失败）';
      return null;
    }
    this.cache = cache;
    const chapter: ReadAloudChapter | null = await this.chapterSource.loadChapter(chapterIndex);
    if (chapter === null) {
      this.lastErrorText = this.chapterSource.errorText().length > 0
        ? this.chapterSource.errorText() : '读不到这一章的正文';
      return null;
    }
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const dao: ReadAloudAudioDownloadDao = new ReadAloudAudioDownloadDao(store);
      const tts = TtsEngineStore.shared().createEngine(engine);
      const routeOf = (raw: string, v: string,
        segmentIndex?: number): AudioDownloadSegmentRoute => {
        const routed: AudioDownloadSegmentRoute = new AudioDownloadSegmentRoute();
        routed.text = this.speakText(raw);
        const choice: SpeechVoiceChoice | null = this.routeFor(raw, v,
          segmentIndex === undefined ? 0 : segmentIndex);
        if (choice !== null) {
          routed.voice = choice.voice;
          routed.engineKey = choice.engineKey;
          routed.engine = choice.engine;
          routed.pitch = choice.pitch;
          routed.speedFactor = choice.speedFactor;
          routed.effectTag = choice.effectTag;
        }
        return routed;
      };
      const service: AudioDownloadService = new AudioDownloadService(cache, tts, dao,
        this.buildConfig(engine), routeOf);
      return await service.downloadChapter(this.bookUrl, chapter, true, onProgress);
    } catch (raw) {
      const err = raw as Error;
      this.lastErrorText = err !== null && err !== undefined && err.message !== undefined
        ? err.message : `${raw}`;
      return null;
    }
  }

  setCastSyntax(config: CastSyntaxConfig | null): void {
    this.castSyntax = config;
    this.chapterSource.setCastInjection(config, this.pendingAssignmentLoader);
    this.refreshVoiceRouter();
  }

  /** 控制器配置：bookUrl / engineKey / voice / speed 是缓存 key 的四个必填维度 */
  private buildConfig(engine: TtsEngineConfig): ReadAloudControllerConfig {
    const config: ReadAloudControllerConfig = new ReadAloudControllerConfig();
    config.bookUrl = this.bookUrl;
    config.engineKey = engine.engineKey;
    config.voice = this.voice;
    config.speed = this.speed;
    config.useCache = true;
    config.autoNextChapter = true;
    config.prefetchRatio = 0.7;
    return config;
  }

  /**
   * 音频缓存：文件后端（`<filesDir>/read_aloud_cache/`）。
   * 建不出来就退成「不缓存」—— 朗读能继续，只是每句都重新合成。
   */
  private static createCache(): SpeechCache | null {
    try {
      return createFileSpeechCache();
    } catch (raw) {
      return null;
    }
  }

  /** 控制器失败时的兜底文案：优先用它自己的 lastError（带引擎名与状态码） */
  private describeControllerError(ctrl: ReadAloudController, fallback: string): string {
    const own: string = ctrl.lastError();
    if (own.length > 0) {
      return TtsEngineStore.sanitize(own, this.engine);
    }
    return fallback;
  }
}

/* ══════════════════════════ 纯文案（可断言） ══════════════════════════ */

/** 朗读页用到的文案/换算（全部静态纯函数，页面直接用） */
export class ReadAloudText {

  /** 状态文案 */
  static stateLabel(state: ReadAloudState): string {
    if (state === ReadAloudState.PLAYING) {
      return '播放中';
    }
    if (state === ReadAloudState.PAUSED) {
      return '已暂停';
    }
    if (state === ReadAloudState.STOPPED) {
      return '已停止';
    }
    return '未开始';
  }

  /** 大按钮文案 */
  static toggleLabel(state: ReadAloudState): string {
    return state === ReadAloudState.PLAYING ? '暂停' : '播放';
  }

  /** 「第 3 / 48 段」；段数为 0 时给占位 */
  static progressText(segmentIndex: number, total: number): string {
    if (total <= 0) {
      return '第 0 / 0 段';
    }
    const shown: number = segmentIndex < 0 ? 0 : segmentIndex + 1;
    return '第 ' + `${shown}` + ' / ' + `${total}` + ' 段';
  }

  /** 段落进度百分比（0..100，给进度条用） */
  static progressPercent(segmentIndex: number, total: number): number {
    if (total <= 0) {
      return 0;
    }
    const shown: number = segmentIndex < 0 ? 0 : segmentIndex + 1;
    const ratio: number = shown / total;
    return Math.round((ratio > 1 ? 1 : ratio) * 100);
  }

  /** 章节行文案：「第 13 章 · 章节标题」 */
  static chapterText(position: ReadAloudPosition): string {
    if (!position.isValid()) {
      return '未定位到章节';
    }
    const title: string = position.chapterTitle.length > 0 ? position.chapterTitle : '（无标题）';
    return title;
  }

  /** 章序号文案（0 基 → 1 基展示） */
  static chapterNumberText(chapterIndex: number): string {
    return chapterIndex < 0 ? '—' : '第 ' + `${chapterIndex + 1}` + ' 章';
  }

  /** 倍速文案（1.0x / 1.5x） */
  static speedText(speed: number): string {
    return TtsEngineStore.formatSpeed(speed) + 'x';
  }

  /** 音量文案（百分比） */
  static volumeText(volume: number): string {
    const v: number = volume < 0 ? 0 : (volume > 1 ? 1 : volume);
    return `${Math.round(v * 100)}` + '%';
  }

  /** 段列表里某一行的序号文案 */
  static segmentLabel(segment: SpeechSegment): string {
    return `${segment.index + 1}`;
  }

  /**
   * 播放位置 → 段列表里第几行需要高亮（-1 = 不高亮）。
   * 抽成纯函数是为了让「高亮对不对」能被断言，而不是只能在真机上看。
   */
  static highlightIndexOf(position: ReadAloudPosition, segments: SpeechSegment[]): number {
    if (!position.isValid() || segments.length === 0) {
      return -1;
    }
    for (let i: number = 0; i < segments.length; i++) {
      const seg: SpeechSegment = segments[i];
      if (seg.index === position.segmentIndex) {
        return i;
      }
    }
    return -1;
  }

  /** 段列表行的 key（段号 + 首字符偏移，换章后不会串行） */
  static segmentKey(segment: SpeechSegment): string {
    return `${segment.index}|${segment.start}|${segment.end}`;
  }
}
