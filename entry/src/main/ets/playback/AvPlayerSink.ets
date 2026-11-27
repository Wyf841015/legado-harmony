/**
 * 真机播放器：把 @kit.MediaKit 的 AVPlayer 收成 ReadAloudController 要的 `AudioSink`。
 *
 * 为什么单独一个文件、且本机不验证：
 *   · `AudioSink` 只有三个方法（play / stop / onEnd），控制器**不 import 任何 @kit**，
 *     状态机能用假 sink 在 Node 里跑断言（169 条）；真正的解码/出声必须上真机，
 *     `.compiler` 的类型检查只能覆盖到「接口实现是否完整、字段类型对不对」，
 *     AVPlayer 的真实行为（能不能解码 mp3、on('completed') 触发几次）无法验证。
 *     把不可验证的东西集中到这一个文件，其它文件就都能被静态检查覆盖。
 *   · 所以本文件里**每一个 MediaKit 调用都包了 try/catch**，失败一律转成
 *     `Promise` 拒绝（控制器会把它变成 PAUSED + 一句人话），绝不把异常抛到 UI 线程外。
 *
 * 模块引入路径说明（重要）：
 *   代码用 `@ohos.multimedia.media`，它就是 `@kit.MediaKit` 里 `export { default as media }
 *   from '@ohos.multimedia.media'` 的同一个命名空间（API 26 下两者完全等价）。
 *   本工程 `.compiler` 的声明集里没有 `@kit.MediaKit.d.ts`，但有 `@ohos.multimedia.media.d.ts`
 *   （`fetch-types.js` 的 ENTRY_MODULES 里已列），所以写 `@ohos.*` 形式能让**本机类型检查真的是绿的**。
 *   真机侧若想统一成 kit 写法，只需把第一行 import 改成
 *   `import { media } from '@kit.MediaKit';`，其余代码一行不用动。
 *
 * 音频落盘：
 *   AVPlayer 不接受内存 buffer（只认 url 或 fdSrc），而合成结果是 ArrayBuffer。
 *   所以每次播放先写到 `context.cacheDir/tts_playback/seg_<时间戳>_<序号>.audio`，
 *   再用 `fd://` 形式交给播放器。用 cacheDir 而不是 filesDir：朗读音频是**可丢弃**的
 *   中间产物（句级缓存另有 readaloud/SpeechCache 负责持久化），系统清缓存时顺手收走即可。
 *
 * 已知边界（真机需复测）：
 *   1. `on('completed')` 是否只触发一次 —— 这里额外做了 `endFired` 去重，
 *      因为多触发一次会让控制器跳句（见 docs/P6-readaloud-handoff.md §4.3）。
 *   2. `fd://` 形式的文件描述符在 release 后必须 closeSync，否则句数多了会 fd 泄漏。
 *   3. 起播超时（AV_START_TIMEOUT_MS）是本地兜底：某些机型 prepare 失败不回 error 事件，
 *      没有超时就会让 `await play()` 永远挂住，表现为「点了播放没反应」。
 */

import media from '@ohos.multimedia.media';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { AudioSink } from '../readaloud/ReadAloudController';
import { FileUtils } from '../utils/FileUtils';

/** 临时音频目录（相对 cacheDir） */
export const AV_TEMP_DIR: string = 'tts_playback';

/** 起播超时（ms）：超过就判失败并降级，避免控制器一直等 play() */
export const AV_START_TIMEOUT_MS: number = 8000;

/** 播放进度回调：控制器据此在 70% 处预取下一句 */
export type AvProgressCallback = (playedMs: number, durationMs: number) => void;

/**
 * AVPlayer 封装的 AudioSink。
 *
 * 使用方式（页面侧装配）：
 * ```typescript
 * const sink = new AvPlayerSink();
 * sink.setProgressListener((played, duration) => {
 *   ctrl.reportProgress(ReadAloudController.progressRatioOf(played, duration));
 * });
 * const ctrl = new ReadAloudController(sink, engine, chapterSource, cache);
 * // 页面临走前：
 * await sink.release();
 * ```
 */
export class AvPlayerSink implements AudioSink {
  /** 当前播放器；null = 没有在播（或已释放） */
  private player: media.AVPlayer | null = null;
  /** 打开中的临时文件 fd（fdSrc 用；release 时必须关掉） */
  private tempFd: number = -1;
  /** 当前临时文件绝对路径 */
  private tempPath: string = '';
  /** 上一个临时文件（起播成功后删掉，避免 cacheDir 里堆文件） */
  private previousTempPath: string = '';

  /** 播完回调（控制器注册） */
  private endCallback: () => void = () => {
  };
  /** 进度回调（页面注册） */
  private progressCallback: AvProgressCallback = (playedMs: number, durationMs: number) => {
  };

  /** 最近一次失败原因（脱敏后的人话；页面可展示） */
  private lastErrorText: string = '';
  /** 本次播放是否已经报过「播完」（去重：多触发会让控制器跳句） */
  private endFired: boolean = false;
  /** 起播超时定时器 id（-1 = 未启动） */
  private startTimer: number = -1;
  /** 临时文件序号（同一毫秒内连续播放也能拿到不同文件名） */
  private seq: number = 0;
  /** 音量 0..1（prepare 完成后才能真正生效，先记下来） */
  private volume: number = 1;
  /** 是否已释放（释放后再 play 直接失败，不再创建播放器） */
  private released: boolean = false;

  /* ────────────────── 对外：AudioSink 三件套 ────────────────── */

  /**
   * 播放一段音频。
   *
   * 语义与 `AudioSink` 的约定一致：Promise 在**开始播放**后 resolve（不等播完）。
   * 任何一步失败（写文件 / 建播放器 / prepare / play）都 reject，消息是给用户看的中文。
   */
  async play(data: ArrayBuffer): Promise<void> {
    if (this.released) {
      throw new Error('播放器已释放，无法继续播放');
    }
    if (data === null || data === undefined || data.byteLength === 0) {
      throw new Error('音频数据为空（0 字节），可能是引擎返回了空响应');
    }
    this.lastErrorText = '';
    this.endFired = false;
    // 上一段（或上一次尝试）的播放器与 fd 先收干净，避免两个播放器同时出声
    await this.releaseQuietly();

    let path: string = '';
    try {
      path = await this.writeTempFile(data);
    } catch (raw) {
      throw new Error('写入临时音频失败：' + AvPlayerSink.reasonOf(raw));
    }

    let player: media.AVPlayer | null = null;
    try {
      player = await media.createAVPlayer();
    } catch (raw) {
      throw new Error('创建播放器失败：' + AvPlayerSink.reasonOf(raw));
    }
    if (player === null || player === undefined) {
      throw new Error('创建播放器失败：系统未返回播放器实例');
    }
    this.player = player;
    this.tempPath = path;

    try {
      this.attachListeners(player);
      this.openTempFile(path, player);
    } catch (raw) {
      await this.releaseQuietly();
      throw new Error('加载音频失败：' + AvPlayerSink.reasonOf(raw));
    }

    // 状态由 stateChange 驱动（initialized → prepare，prepared → play），
    // 这里只等「真的开始出声」或「失败/超时」。
    try {
      await this.waitForStart();
    } catch (raw) {
      this.lastErrorText = AvPlayerSink.reasonOf(raw);
      await this.releaseQuietly();
      throw new Error(this.lastErrorText);
    }
    // 起播成功：上一个临时文件此时确定没在被读，可以删了
    this.dropPreviousTemp();
  }

  /**
   * 立即停止。
   *
   * 注意这是**同步**方法（`AudioSink` 的签名如此）：内部用 stop()+release() 的 Promise
   * 但不等它，只挂 catch —— 控制器 stop 之后马上可能 play 下一段，
   * 而 `play()` 自己会先 await 一遍清理，所以不会出现「旧的没停、新的已开」。
   */
  stop(): void {
    const player: media.AVPlayer | null = this.player;
    this.player = null;
    // 正在起播时被停：让 play() 的 Promise 以「已成功返回」结束而不是 reject ——
    // 用户按暂停不该在界面上变成一条「播放失败」的红字。
    this.settleStartOk();
    this.closeTempFile();
    if (player === null) {
      return;
    }
    try {
      player.stop().then((): void => {
        AvPlayerSink.releasePlayer(player);
      }).catch((raw: ESObject): void => {
        // 已经 stopped/released 的播放器 stop() 会失败，属正常情况
        AvPlayerSink.releasePlayer(player);
      });
    } catch (raw) {
      AvPlayerSink.releasePlayer(player);
    }
  }

  /** 注册「播完了」回调（重复注册覆盖，与 AudioSink 约定一致） */
  onEnd(cb: () => void): void {
    this.endCallback = cb;
  }

  /* ────────────────── 对外：页面要用的附加能力 ────────────────── */

  /** 注册播放进度回调（用来驱动 70% 预取；页面 onDisappear 时传空实现即可） */
  setProgressListener(cb: AvProgressCallback): void {
    this.progressCallback = cb;
  }

  /** 运行中调音量（0..1）；播放器不在就只记值，下次 prepare 时生效 */
  setVolume(volume: number): void {
    let v: number = volume;
    if (v < 0) {
      v = 0;
    }
    if (v > 1) {
      v = 1;
    }
    this.volume = v;
    const player: media.AVPlayer | null = this.player;
    if (player === null) {
      return;
    }
    try {
      player.setVolume(v);
    } catch (raw) {
      // 状态不对时（如还没 prepared）设音量会失败，下一次 prepare 会补上
      this.lastErrorText = '设置音量失败：' + AvPlayerSink.reasonOf(raw);
    }
  }

  /** 当前音量 */
  getVolume(): number {
    return this.volume;
  }

  /** 最近一次失败原因（空串 = 没问题） */
  lastError(): string {
    return this.lastErrorText;
  }

  /** 当前是否有一个活着的播放器 */
  isActive(): boolean {
    return this.player !== null;
  }

  /** 页面退出时调用：停播 + 释放播放器 + 关 fd + 删临时文件 */
  async release(): Promise<void> {
    this.released = true;
    await this.releaseQuietly();
    this.dropPreviousTemp();
    if (this.tempPath.length > 0) {
      await AvPlayerSink.deleteFileQuietly(this.tempPath);
      this.tempPath = '';
    }
  }

  /* ────────────────── 内部：播放器生命周期 ────────────────── */

  /** 挂事件监听：stateChange 驱动 prepare/play，error 转成失败，timeUpdate 报进度 */
  private attachListeners(player: media.AVPlayer): void {
    player.on('stateChange', (state: media.AVPlayerState): void => {
      this.handleState(player, state);
    });
    player.on('error', (err: BusinessError): void => {
      const message: string = '播放器错误(' + err.code + ')：' + err.message;
      this.lastErrorText = message;
      this.settleStartFailure(message);
    });
    player.on('timeUpdate', (time: number): void => {
      const current: media.AVPlayer | null = this.player;
      if (current === null) {
        return;
      }
      let duration: number = 0;
      try {
        duration = current.duration;
      } catch (raw) {
        duration = 0;
      }
      this.progressCallback(time, duration);
    });
    player.on('durationUpdate', (duration: number): void => {
      const current: media.AVPlayer | null = this.player;
      if (current === null || duration <= 0) {
        return;
      }
      let played: number = 0;
      try {
        played = current.currentTime;
      } catch (raw) {
        played = 0;
      }
      this.progressCallback(played, duration);
    });
  }

  /** 状态机推进（AVPlayer 的 prepare/play 只能在特定状态下调用，必须由事件驱动） */
  private handleState(player: media.AVPlayer, state: media.AVPlayerState): void {
    if (this.player !== player) {
      return; // 旧播放器的迟到事件：忽略（stop 之后仍可能收到）
    }
    if (state === 'initialized') {
      try {
        player.prepare().catch((raw: ESObject): void => {
          this.settleStartFailure('prepare 失败：' + AvPlayerSink.reasonOf(raw));
        });
      } catch (raw) {
        this.settleStartFailure('prepare 失败：' + AvPlayerSink.reasonOf(raw));
      }
      return;
    }
    if (state === 'prepared') {
      this.applyVolume(player);
      try {
        player.play().catch((raw: ESObject): void => {
          this.settleStartFailure('play 失败：' + AvPlayerSink.reasonOf(raw));
        });
      } catch (raw) {
        this.settleStartFailure('play 失败：' + AvPlayerSink.reasonOf(raw));
      }
      return;
    }
    if (state === 'playing') {
      this.settleStartOk();
      return;
    }
    if (state === 'completed') {
      // 先让 play() 的 Promise 有个着落（极短音频可能没经过 playing 就 completed）
      this.settleStartOk();
      this.fireEnd();
      return;
    }
    if (state === 'error') {
      const message: string = this.lastErrorText.length > 0 ? this.lastErrorText : '播放器进入 error 状态';
      this.settleStartFailure(message);
    }
  }

  /** prepare 完成后补一次音量（音量只能在 prepared 之后设置） */
  private applyVolume(player: media.AVPlayer): void {
    try {
      player.setVolume(this.volume);
    } catch (raw) {
      // 不支持设音量不算失败，保持默认音量继续播
    }
  }

  /** 播完事件去重后转给控制器 */
  private fireEnd(): void {
    if (this.endFired) {
      return;
    }
    this.endFired = true;
    this.endCallback();
  }

  /** 释放播放器（停掉 fd 与监听），任何异常都吞掉 —— 清理路径不该再抛 */
  private async releaseQuietly(): Promise<void> {
    this.settleStartOk();
    this.clearStartTimer();
    const player: media.AVPlayer | null = this.player;
    this.player = null;
    this.closeTempFile();
    if (player === null) {
      return;
    }
    try {
      await player.release();
    } catch (raw) {
      // release 失败只可能是已经 released：不影响后续新建播放器
    }
  }

  /** 静态释放（stop() 的 Promise 链里用；拿不到 this 时也要能收尾） */
  private static releasePlayer(player: media.AVPlayer): void {
    try {
      player.release().catch((raw: ESObject): void => {
        // 已经释放：忽略
      });
    } catch (raw) {
      // 已经释放：忽略
    }
  }

  /* ────────────────── 内部：临时文件 ────────────────── */

  /**
   * ArrayBuffer → cacheDir 下的临时文件。
   * AVPlayer 不接受内存 buffer，这一步没法省。
   */
  private async writeTempFile(data: ArrayBuffer): Promise<string> {
    const cacheDir: string = FileUtils.cacheDir();
    if (cacheDir.length === 0) {
      throw new Error('缓存目录不可用（FileUtils 未初始化）');
    }
    const dir: string = FileUtils.getPath(cacheDir, [AV_TEMP_DIR]);
    await FileUtils.makeDirs(dir);
    this.seq++;
    const name: string = 'seg_' + `${Date.now()}` + '_' + `${this.seq}` + '.audio';
    const path: string = FileUtils.getPath(dir, [name]);
    const ok: boolean = await FileUtils.writeBytes(path, new Uint8Array(data));
    if (!ok) {
      throw new Error('写文件返回失败：' + name);
    }
    return path;
  }

  /**
   * 打开临时文件并把 fd 交给播放器。
   * 用 `fd://<fd>` 而不是 `file://<path>`：沙箱路径的 file:// 形式在部分机型上
   * 需要额外授权，fd 形式是官方文档里给应用沙箱文件的写法。
   */
  private openTempFile(path: string, player: media.AVPlayer): void {
    const file: fs.File = fs.openSync(path, fs.OpenMode.READ_ONLY);
    this.tempFd = file.fd;
    const descriptor: media.AVFileDescriptor = {
      fd: this.tempFd,
      offset: 0,
      length: fs.statSync(path).size,
    };
    player.fdSrc = descriptor;
  }

  /** 关掉临时文件句柄（句数多了不关会 fd 泄漏） */
  private closeTempFile(): void {
    const fd: number = this.tempFd;
    this.tempFd = -1;
    if (fd < 0) {
      return;
    }
    try {
      fs.closeSync(fd);
    } catch (raw) {
      // 已经关了 / 播放器自己关了：忽略
    }
  }

  /** 起播成功后删掉上一个临时文件 */
  private dropPreviousTemp(): void {
    const old: string = this.previousTempPath;
    this.previousTempPath = this.tempPath;
    if (old.length === 0 || old === this.tempPath) {
      return;
    }
    AvPlayerSink.deleteFileQuietly(old);
  }

  /** 删文件不抛（缓存目录本身由系统兜底清理） */
  private static async deleteFileQuietly(path: string): Promise<void> {
    try {
      await FileUtils.deletePath(path, true);
    } catch (raw) {
      // 删不掉就留着，cacheDir 会被系统回收
    }
  }

  /* ────────────────── 内部：起播等待与超时 ────────────────── */

  /**
   * 等一次「起播成功 or 失败」。
   *
   * 为什么不用 `await player.prepare()` 直连：fdSrc 赋值后状态从 idle → initialized 是
   * **异步**的，立刻调 prepare() 会撞上 5400102（操作不允许）。所以必须由 stateChange
   * 驱动，这里只负责把「成功/失败/超时」三路收成一个 Promise。
   */
  private waitForStart(): Promise<void> {
    return new Promise<void>((resolve: () => void, reject: (e: Error) => void): void => {
      this.startOk = (): void => {
        this.clearStartTimer();
        this.startOk = null;
        this.startErr = null;
        resolve();
      };
      this.startErr = (message: string): void => {
        this.clearStartTimer();
        this.startOk = null;
        this.startErr = null;
        reject(new Error(message));
      };
      this.startTimer = setTimeout((): void => {
        this.startTimer = -1;
        const fail: ((m: string) => void) | null = this.startErr;
        if (fail !== null) {
          fail('起播超时（' + `${AV_START_TIMEOUT_MS}` + 'ms 内没有开始播放）');
        }
      }, AV_START_TIMEOUT_MS);
    });
  }

  /** 本次起播的 resolve / reject 钩子（同一时刻只有一组） */
  private startOk: (() => void) | null = null;
  private startErr: ((message: string) => void) | null = null;

  /** 标记起播成功（已成功的话重复调用无副作用） */
  private settleStartOk(): void {
    const ok: (() => void) | null = this.startOk;
    if (ok !== null) {
      ok();
    }
  }

  /** 标记起播失败（message 必须非空；取消等待走 settleStartOk，不产生错误文案） */
  private settleStartFailure(message: string): void {
    const fail: ((m: string) => void) | null = this.startErr;
    if (fail === null || message.length === 0) {
      return;
    }
    fail(message);
  }

  /** 清起播超时定时器 */
  private clearStartTimer(): void {
    const timer: number = this.startTimer;
    this.startTimer = -1;
    if (timer < 0) {
      return;
    }
    try {
      clearTimeout(timer);
    } catch (raw) {
      // 定时器已经触发过：忽略
    }
  }

  /* ────────────────── 内部：错误文案 ────────────────── */

  /**
   * 异常 → 一句人话。
   * MediaKit 的错误是 BusinessError（带 code/message），普通异常走 message。
   * 文案里**不带任何 url / header / key**，可以直接显示给用户或写日志。
   */
  static reasonOf(raw: ESObject): string {
    if (raw === null || raw === undefined) {
      return '未知错误';
    }
    const be: BusinessError = raw as BusinessError;
    if (be.code !== undefined && be.message !== undefined && be.message.length > 0) {
      return 'code ' + `${be.code}` + '：' + be.message;
    }
    const err: Error = raw as Error;
    if (err !== undefined && err !== null && err.message !== undefined && err.message.length > 0) {
      return err.message;
    }
    return `${raw}`;
  }
}
