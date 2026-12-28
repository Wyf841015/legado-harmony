/**
 * 鸿蒙系统朗读引擎（CoreSpeechKit / @hms.ai.textToSpeech）。
 *
 * 为什么要在 HTTP / 云端之外再加一个系统引擎：
 *   · 离线可用：不依赖任何第三方接口，断网也能读；
 *   · 零配置：用户不必填 Key / URL，装上就能用（作为默认引擎）；
 *   · 合规：语音数据不出设备（系统离线合成）。
 *
 * 与 HTTP 引擎的差异（决定了实现方式）：
 *   1. 系统 API 的 `speak()` 是「合成 + 播放」一体，而本工程的朗读控制器需要
 *      **先拿到音频字节**（缓存、预取、倍速、字幕对齐都在控制器里）。
 *      所以这里用 `setListener().onData` 收 PCM 分片，自己封成 WAV 返回 ——
 *      播放仍走既有的 AvPlayerSink，控制器的能力一个都不用改。
 *   2. 系统 TTS 全设备最多 3 个实例，且同一实例并发 speak 会串音。
 *      因此本类**只持有一个实例**，并用 promise 链把请求串行化。
 *   3. PCM 没有容器头，AVPlayer 认不出格式 —— 交给 WavEncoder 补 44 字节头。
 *
 * 语速：系统 API 的语速通过 extraParams 下发（文档口径为 0.5~2.0 的倍率）。
 * 若某机型不接受该键，会返回 401；这里做一次**去参数重试**，保证至少能出声，
 * 而不是整段朗读失败。
 */

import { textToSpeech } from '@kit.CoreSpeechKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { TtsEngine, TtsEngineError } from './TtsEngine';
import { wavFromPcm, concatChunks, SYSTEM_TTS_SAMPLE_RATE } from './WavEncoder';

/** 单次合成超时（毫秒）：一段正文正常 1~3 秒，30 秒还没完按失败处理 */
const SYNTH_TIMEOUT_MS: number = 30000;
/** 默认音色：13 = 聆小珊（女声，中文，随系统内置） */
export const SYSTEM_TTS_DEFAULT_PERSON: number = 13;
/** 系统引擎在配置里的固定 key */
export const SYSTEM_TTS_ENGINE_KEY: string = 'system:builtin';
/** 引擎实例名（系统要求不能是随机数，用于区分多实例） */
const SYSTEM_TTS_INSTANCE_NAME: string = 'legado-harmony-reader';

/** 系统音色信息（listVoices 的投影，供设置页展示） */
export class SystemVoiceInfo {
  /** 音色编号（创建引擎时传 person） */
  person: number = 0;
  /** 语言，如 zh-CN */
  language: string = 'zh-CN';
  /** 性别：male / female / 空 */
  gender: string = '';
  /** 描述（系统给的展示名） */
  description: string = '';
  /** 风格 */
  style: string = '';
  /** 下载状态：'0' 未下载 / '1' 已下载 / 空=未知；未下载的音色需先 downloadVoice */
  status: string = '';

  constructor(person: number = 0, language: string = 'zh-CN', gender: string = '',
    description: string = '', style: string = '', status: string = '') {
    this.person = person;
    this.language = language;
    this.gender = gender;
    this.description = description;
    this.style = style;
    this.status = status;
  }

  /** 展示名：优先系统描述，否则「音色 N」 */
  label(): string {
    const desc: string = this.description.trim();
    if (desc.length > 0) {
      return desc;
    }
    return `音色 ${this.person}`;
  }

  /**
   * 是否已下载（可直接离线合成）。
   *
   * 真机实测：HarmonyOS 7 返回的 status 是 **'INSTALLED' / 'GA'**，不是文档写的 '0'/'1'。
   * 因此按「已安装」白名单判断；文档口径的 '1' 一并兼容。
   * 注意 21（凌飞哲）/8（英文 Laura）虽然报 GA，模型其实没下载 —— 直接合成会抛
   * `HyVoiceSynthesizer error: Invalid relative path`，必须先走 downloadVoice。
   */
  isReady(): boolean {
    const value: string = this.status.trim().toUpperCase();
    return value === 'INSTALLED' || value === '1';
  }
}

/** 一次合成请求的上下文（按 requestId 分发回调） */
class SpeakRequest {
  requestId: string = '';
  chunks: Uint8Array[] = [];
  /** 每个分片对应的序号（按到达顺序记录，收尾时按序号排序，避免乱序拼出杂音） */
  sequences: number[] = [];
  settled: boolean = false;
  timer: number = -1;
  onDone: (audio: ArrayBuffer) => void = (): void => {
  };
  onFail: (message: string, code: number) => void = (): void => {
  };
}

export class SystemTtsEngine implements TtsEngine {
  private static instance: SystemTtsEngine | null = null;

  /** 系统引擎实例（全设备最多 3 个，本应用只占 1 个） */
  private engine: textToSpeech.TextToSpeechEngine | null = null;
  /** 当前在飞的请求（系统同一实例不并发，用队列串行） */
  private current: SpeakRequest | null = null;
  /** 串行队列尾 */
  private tail: Promise<void> = Promise.resolve();
  /** 默认音色 */
  private person: number = SYSTEM_TTS_DEFAULT_PERSON;
  /**
   * 当前**引擎实例**是用哪个音色创建的。
   *
   * 必须和 person 分开：createEngine 时 person 是固定的，改 person 只是改「下次该用谁」，
   * 不重建实例就一直用旧音色（真机表现：切到男声后试听，系统日志里 person 仍是 13）。
   */
  private enginePerson: number = 0;
  /** 语言 */
  private language: string = 'zh-CN';
  /** requestId 自增（只允许字母数字） */
  private seq: number = 0;

  /** 全局单例：避免重复创建实例（系统限制 3 个） */
  static shared(): SystemTtsEngine {
    if (SystemTtsEngine.instance === null) {
      SystemTtsEngine.instance = new SystemTtsEngine();
    }
    return SystemTtsEngine.instance;
  }

  /** 设置默认音色（设置页选中后调用；下次合成立即生效） */
  setPerson(person: number): void {
    if (person > 0) {
      this.person = person;
    }
  }

  /** 当前音色 */
  getPerson(): number {
    return this.person;
  }

  /** 引擎自述（日志用） */
  describe(): string {
    return `系统朗读（鸿蒙 · ${this.language} · 音色 ${this.person}）`;
  }

  /* ────────────────── 引擎生命周期 ────────────────── */

  /**
   * 懒创建 + 注册监听。
   * engine 为空或创建失败都会抛错，由 synthesize 统一转成 TtsEngineError。
   */
  private async ensureEngine(): Promise<textToSpeech.TextToSpeechEngine> {
    if (this.engine !== null) {
      return this.engine;
    }
    const extra: Record<string, Object> = {
      'name': SYSTEM_TTS_INSTANCE_NAME,
      // 后台播放：朗读切后台不中断（与本应用 module.json5 的 audioPlayback 声明配套）
      'isBackStage': true
    };
    const params: textToSpeech.CreateEngineParams = {
      language: this.language,
      person: this.person,
      online: 1, // 1 = 离线（系统当前只支持离线）
      extraParams: extra
    };
    const created: textToSpeech.TextToSpeechEngine = await textToSpeech.createEngine(params);
    this.enginePerson = this.person;
    const listener: textToSpeech.SpeakListener = {
      onStart: (requestId: string): void => {
        // 开始合成：不需要动作，等 onData/onComplete
      },
      onComplete: (requestId: string): void => {
        this.finish(requestId, '');
      },
      onStop: (requestId: string): void => {
        this.finish(requestId, '合成被中断');
      },
      onError: (requestId: string, errorCode: number, errorMessage: string): void => {
        this.fail(requestId, errorMessage, errorCode);
      },
      onData: (requestId: string, audio: ArrayBuffer,
        response: textToSpeech.SynthesisResponse): void => {
        const req: SpeakRequest | null = this.current;
        if (req === null || req.requestId !== requestId || req.settled) {
          return;
        }
        if (audio !== undefined && audio !== null && audio.byteLength > 0) {
          req.chunks.push(new Uint8Array(audio));
          req.sequences.push(response === undefined || response === null ? req.chunks.length - 1
            : response.sequence);
        }
      }
    };
    created.setListener(listener);
    this.engine = created;
    return created;
  }

  /** 正常收尾：拼 PCM → 封 WAV */
  private finish(requestId: string, reason: string): void {
    const req: SpeakRequest | null = this.current;
    if (req === null || req.requestId !== requestId || req.settled) {
      return;
    }
    req.settled = true;
    if (req.timer >= 0) {
      clearTimeout(req.timer);
      req.timer = -1;
    }
    if (reason.length > 0) {
      req.onFail(reason, 0);
      return;
    }
    const ordered: Uint8Array[] = SystemTtsEngine.orderBySequence(req.chunks, req.sequences);
    const pcm: Uint8Array = concatChunks(ordered);
    const wav: ArrayBuffer = wavFromPcm(pcm, SYSTEM_TTS_SAMPLE_RATE);
    if (wav.byteLength === 0) {
      req.onFail('系统 TTS 没有返回音频数据', 0);
      return;
    }
    req.onDone(wav);
  }

  /** 失败收尾 */
  private fail(requestId: string, message: string, code: number): void {
    const req: SpeakRequest | null = this.current;
    if (req === null || req.requestId !== requestId || req.settled) {
      return;
    }
    req.settled = true;
    if (req.timer >= 0) {
      clearTimeout(req.timer);
      req.timer = -1;
    }
    req.onFail(message.length > 0 ? message : '系统 TTS 合成失败', code);
  }

  /* ────────────────── 合成 ────────────────── */

  /**
   * 合成一段文本 → WAV 字节。
   *
   * 串行化：同一系统引擎实例并发 speak 会串音，所以用 promise 链排队。
   * 排队期间上层若 stop 了，这里仍会跑完（上层用 runToken 判失效），
   * 不做取消是为了不把「取消」语义扩散到引擎层。
   */
  async synthesize(text: string, voice: string, speed: number,
    pitch: number = 1): Promise<ArrayBuffer> {
    const body: string = text.trim();
    if (body.length === 0) {
      throw new TtsEngineError(this.describe(), '文本为空', 0, '', '');
    }
    const prev: Promise<void> = this.tail;
    let release: () => void = (): void => {
    };
    this.tail = new Promise<void>((resolve: () => void): void => {
      release = resolve;
    });
    await prev;
    try {
      return await this.speakOnce(body, voice, speed, true, pitch);
    } catch (raw) {
      // 带语速参数被拒（部分机型/版本不认）→ 去参数重试一次，保证能出声
      const err: TtsEngineError = raw as TtsEngineError;
      if (err !== null && err !== undefined && err.statusCode === 401) {
        return await this.speakOnce(body, voice, speed, false, pitch);
      }
      throw raw as Error;
    } finally {
      release();
    }
  }

  /**
   * 真正调用系统 speak 并等待音频。
   * @param withExtras false 时只发文档字段，不带语速/音量/音调
   */
  private async speakOnce(text: string, voice: string, speed: number,
    withExtras: boolean, pitch: number = 1): Promise<ArrayBuffer> {
    const engine: textToSpeech.TextToSpeechEngine = await this.ensureEngine();
    const person: number = SystemTtsEngine.personOf(voice, this.person);
    // 音色与「实例实际创建时的音色」不一致 → 必须重建实例（createEngine 时 person 就固定了）
    if (person !== this.enginePerson) {
      await this.releaseEngine();
      this.person = person;
      return await this.speakOnce(text, voice, speed, withExtras, pitch);
    }
    this.seq++;
    const requestId: string = `legado${this.seq}`;
    const result: Promise<ArrayBuffer> = new Promise<ArrayBuffer>(
      (resolve: (v: ArrayBuffer) => void, reject: (e: Object) => void): void => {
        const req: SpeakRequest = new SpeakRequest();
        req.requestId = requestId;
        req.onDone = resolve;
        req.onFail = (message: string, code: number): void => {
          reject(new TtsEngineError(this.describe(), message, code, '', `请求 ${requestId}`));
        };
        req.timer = setTimeout((): void => {
          this.fail(requestId, '系统 TTS 合成超时', 0);
        }, SYNTH_TIMEOUT_MS);
        this.current = req;
      });

    const extra: Record<string, Object> = {
      'style': 'interaction-broadcast',
      'locate': 'CN',
      'name': SYSTEM_TTS_INSTANCE_NAME,
      'isBackStage': true,
      // 这三个是「拿到音频字节」的关键（真机实测：playType=1 时 onComplete 有、onData 一个都没有）：
      //   playType=0    → 只合成、返回音频流（1 = 合成并播报，不返回数据）
      //   audioType=pcm → 回调 PCM 分片
      //   queueMode=0   → 排队而不是打断上一句
      'audioType': 'pcm',
      'playType': 0,
      'queueMode': 0,
      'languageContext': 'zh-CN'
    };
    if (withExtras) {
      // 语速：系统口径为 0.5~2.0 的倍率；控制器给的 speed 已是倍速，直接夹取
      extra['speed'] = Math.min(2.0, Math.max(0.5, speed));
      extra['volume'] = 1.0;
      // 音高倍率：音效预设按角色下发；1.0 = 不变声
      extra['pitch'] = Math.min(2.0, Math.max(0.5, pitch > 0 ? pitch : 1));
    }
    const speakParams: textToSpeech.SpeakParams = {
      requestId: requestId,
      extraParams: extra
    };
    engine.speak(text, speakParams);
    return await result;
  }

  /** 释放当前引擎实例（换音色 / 出错重建时用） */
  private async releaseEngine(): Promise<void> {
    const old: textToSpeech.TextToSpeechEngine | null = this.engine;
    this.engine = null;
    this.enginePerson = 0;
    this.current = null;
    if (old === null) {
      return;
    }
    try {
      old.stop();
    } catch (raw) {
      // 停止失败不影响后续重建
    }
    try {
      old.shutdown();
    } catch (raw) {
      // shutdown 失败交给 GC
    }
  }

  /** 停止当前合成（页面 stop 时调用；不抛错） */
  stop(): void {
    const req: SpeakRequest | null = this.current;
    if (req !== null) {
      this.fail(req.requestId, '已停止', 0);
    }
    const engine: textToSpeech.TextToSpeechEngine | null = this.engine;
    if (engine !== null) {
      try {
        engine.stop();
      } catch (raw) {
        // 未在合成中调用 stop 会抛错，忽略
      }
    }
  }

  /* ────────────────── 音色 ────────────────── */

  /**
   * 查询系统支持的离线音色。
   * 失败返回空数组（设置页据此显示「查不到音色」而不是崩掉）。
   */
  async listVoices(): Promise<SystemVoiceInfo[]> {
    const out: SystemVoiceInfo[] = [];
    try {
      // requestId 必须每次唯一（系统口径：同一实例内只能用一次）。
      // 写死 'query1' 时第一次能查到、第二次返回空数组 —— 真机踩过。
      this.seq++;
      const query: textToSpeech.VoiceQuery = { requestId: `list${this.seq}`, online: 1 };
      const list: textToSpeech.VoiceInfo[] = await textToSpeech.listVoices(query);
      let pending: string = '';
      for (let i: number = 0; i < list.length; i++) {
        // 只记未安装的：正常设备上这条日志应当为空，排障时一眼看出缺哪个模型
        if (`${list[i].status}`.toUpperCase() !== 'INSTALLED') {
          pending += `${list[i].person}(${list[i].status}) `;
        }
      }
      if (pending.length > 0) {
        console.info('[SystemTts] 未安装音色: ' + pending);
      }
      for (let i: number = 0; i < list.length; i++) {
        const v: textToSpeech.VoiceInfo = list[i];
        out.push(new SystemVoiceInfo(v.person, v.language, v.gender,
          v.description, v.style, v.status === undefined ? '' : `${v.status}`));
      }
    } catch (raw) {
      return out;
    }
    return out;
  }

  /**
   * 按分片序号排序（onData 的到达顺序不保证等于播放顺序）。
   * 序号缺失/重复时退化为原顺序，保证「有数据就尽量播」而不是整段失败。
   */
  static orderBySequence(chunks: Uint8Array[], sequences: number[]): Uint8Array[] {
    if (chunks.length <= 1 || sequences.length !== chunks.length) {
      return chunks;
    }
    const index: number[] = [];
    for (let i: number = 0; i < chunks.length; i++) {
      index.push(i);
    }
    index.sort((a: number, b: number): number => sequences[a] - sequences[b]);
    const out: Uint8Array[] = [];
    for (let i: number = 0; i < index.length; i++) {
      out.push(chunks[index[i]]);
    }
    return out;
  }

  /**
   * 下载离线音色（男声 21 / 英文 Laura 8 这类非内置音色）。
   *
   * 系统侧是「一次 downloadVoice 调用 + 一个 DownloadResponse 对象事件」的模型：
   *   downloadVoice(params, cb) 的 cb 拿到 response 后，再 response.on('progress'|'complete'|'error')。
   * 这里把它折叠成三个回调给 UI，避免页面去管事件注销。
   *
   * @param person 音色编号（listVoices 的结果）
   * @param language 语言（zh-CN / en-US）
   * @param style 风格（listVoices 回填，通常 interaction-broadcast）
   * @param onProgress 进度（系统给的是百分比字符串；进度文案直接用）
   * @param onDone 下载完成（回传 person，UI 据此刷新音色状态）
   * @param onFail 失败（人话消息）
   */
  downloadVoice(person: number, language: string, style: string,
    onProgress: (text: string) => void,
    onDone: (person: number) => void,
    onFail: (message: string) => void): void {
    this.seq++;
    const params: textToSpeech.VoiceDownload = {
      requestId: `download${this.seq}`,
      language: language.length > 0 ? language : this.language,
      person: person,
      style: style.length > 0 ? style : 'interaction-broadcast'
    };
    textToSpeech.downloadVoice(params,
      (err: BusinessError, response: textToSpeech.DownloadResponse): void => {
        if (err !== null && err !== undefined && err.code !== 0) {
          // 1002300010 = 该音色已下载过，按成功处理（UI 只是需要刷新状态）
          if (err.code === 1002300010) {
            onDone(person);
            return;
          }
          onFail(`下载失败（${err.code}）：${err.message}`);
          return;
        }
        if (response === undefined || response === null) {
          onFail('下载失败：系统没有返回下载句柄');
          return;
        }
        response.on('progress', (text: string): void => {
          onProgress(text);
        });
        response.on('complete', (voice: textToSpeech.VoiceInfo): void => {
          onDone(voice === undefined || voice === null ? person : voice.person);
        });
        response.on('error', (error: BusinessError): void => {
          onFail(`下载失败（${error.code}）：${error.message}`);
        });
      });
  }

  /** voice 字符串 → person 数字（兼容 "" / "13" / "person:13"） */  static personOf(voice: string, fallback: number): number {    const text: string = (voice === undefined || voice === null) ? '' : `${voice}`.trim();
    if (text.length === 0) {
      return fallback;
    }
    const digits: string = text.replace(/[^0-9]/g, '');
    if (digits.length === 0) {
      return fallback;
    }
    const n: number = Number.parseInt(digits, 10);
    return Number.isNaN(n) || n <= 0 ? fallback : n;
  }
}
