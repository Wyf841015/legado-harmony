/**
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/data/entities/HttpTTS.kt
 *     → url 模板 + {{speakText}} / {{speakSpeed}} 占位符 + header + contentType 的语义
 *   · app/src/main/java/io/legado/app/data/entities/CloudTtsEngineEntity.kt
 *     → 云端引擎的 baseUrl / apiKey / model / audioFormat 字段
 *   · app/src/main/java/io/legado/app/models/AudioTTS.kt / HttpReadAloudService.kt
 *     → 「一段文本 → 一段音频字节」的引擎边界（legado 里散在 Service 中，这里收成一个接口）
 *
 * 与 Kotlin 侧的差异（都是为了让引擎层**能脱离真机验证**）：
 *   1. legado 的合成入口是 `HttpReadAloudService`（Activity/Service 里直接发请求、直接写文件），
 *      本文件把它拆成三段：**纯逻辑**（模板替换 / 请求构建 / 响应解码）留在这里，
 *      **网络 IO** 走注入的 `TtsTransport`，**落盘** 走 SpeechCache。
 *      这样模板与解码可以 Node 转译后直接跑断言，不需要模拟器。
 *   2. `{{speakSpeed}}` 的口径：legado 的 HttpTTS.speed 是 0..80，实际倍速 = (speed+5)/10。
 *      这里 `resolveSpeakSpeed(源 speed, 用户倍速)` 把两者合成一个出口值，
 *      并且**同时**提供 `{{speakSpeedTimes}}`（"1.5" 这种倍速写法）给只认浮点倍速的源。
 *   3. 返回格式新增显式的 `TtsResponseFormat`：`contentType` 命中 json 或正文以 '{' 开头时，
 *      按 `base64_json` 解析（第三方 TTS 经常把音频塞在 JSON 的 base64 字段里）；
 *      否则一律当裸音频字节。legado 侧是调用方在 JS 里手写 base64 解码，容易出错。
 *   4. 引擎失败一律抛 `TtsEngineError`，**消息里带引擎名 + 状态码 + url 摘要**：
 *      朗读链路是多引擎混跑（HTTP 源 / 云端），只抛 "请求失败" 没法定位是哪个源炸了。
 *
 * 本文件只 import utils/JsonUtils（纯函数、不碰 @kit），因此可被 Node 转译执行。
 * 真正的 HTTP 实现在 HttpTtsTransport.ets（那一层才 import @kit.NetworkKit）。
 */

import { JsonUtils, JsonResult } from '../utils/JsonUtils';

/* ══════════════════════════ 引擎类型 ══════════════════════════ */

/** 引擎种类；与 legado ReadAloudVoice.ENGINE_* 的取值保持一致（存量数据直接对齐） */
export enum TtsEngineKind {
  /** 系统 TTS（真机 @kit.MediaKit，本任务不实现，见 docs） */
  SYSTEM = 'system',
  /** 用户配置的 httpTTS 源 */
  HTTP = 'http',
  /** 云端 TTS（OpenAI / Azure / Gemini 等） */
  CLOUD = 'cloud_tts',
}

/** 响应体格式 */
export enum TtsResponseFormat {
  /** 自动：contentType 含 json 或正文以 '{' 开头 → BASE64_JSON，否则 RAW */
  AUTO = 'auto',
  /** 裸音频字节（audio/mpeg、audio/wav、pcm…） */
  RAW = 'raw',
  /** JSON 里某个字段是 base64 音频 */
  BASE64_JSON = 'base64_json',
}

/** 云端引擎的接入风格（决定请求怎么拼） */
export enum CloudTtsRequestStyle {
  /** OpenAI /audio/speech：JSON body，直接回音频字节 */
  OPENAI_JSON = 'openai_json',
  /** Azure Speech：SSML body，直接回音频字节 */
  AZURE_SSML = 'azure_ssml',
  /** 通用 JSON：自己拼 {"text","voice","speed"}，音频在 JSON 的 base64 字段里 */
  GENERIC_JSON = 'generic_json',
}

/** 云端厂商；style 由本文件映射，未知厂商一律走 GENERIC_JSON */
export enum CloudTtsProvider {
  OPENAI_SPEECH = 'openai_speech',
  AZURE_SPEECH = 'azure_speech',
  GEMINI_TTS = 'gemini_tts',
  MIMO = 'mimo',
  VOLCENGINE = 'volcengine',
  ALIBABA_CLOUD = 'alibaba_cloud',
  AWS_POLLY = 'aws_polly',
}

/**
 * 合成引擎的统一能力：**一段文本 → 一段音频字节**。
 *
 * 这是朗读链路唯一的引擎边界，上层（ReadAloudController）只认这个接口：
 * 换 HTTP 源、换云端、将来接系统 TTS，都不用改播放控制器。
 */
export interface TtsEngine {
  /**
   * @param text 待合成文本（已由 SpeechSplitter 切好的整句）
   * @param voice 音色标识（httpTTS 源里一般不用；云端是 voice/name 字段）
   * @param speed 播放倍速，1.0 = 原速；由引擎按自身能力映射（HTTP 源会换算成 0..80）
   * @param pitch 音高倍率，1.0 = 不变声；系统 TTS 通过 extra['pitch'] 下发，其余引擎可忽略
   * @returns 音频字节；失败时抛 TtsEngineError
   */
  synthesize(text: string, voice: string, speed: number, pitch?: number): Promise<ArrayBuffer>;
}

/** 引擎自述信息（日志 / 缓存 key / 设置页展示用，不参与合成） */
export class TtsEngineInfo {
  engineKey: string = '';
  name: string = '';
  kind: TtsEngineKind = TtsEngineKind.HTTP;

  constructor(engineKey: string = '', name: string = '', kind: TtsEngineKind = TtsEngineKind.HTTP) {
    this.engineKey = engineKey;
    this.name = name;
    this.kind = kind;
  }
}

/**
 * 引擎错误：把「哪个引擎 / 什么状态码 / 哪个地址」一起带出去。
 *
 * 为什么不用裸 Error：朗读失败时用户看到的是「朗读中断」，日志里必须能回答
 * 「是 5xx 还是 401 还是正文不是音频」，否则排查只能靠猜。
 */
export class TtsEngineError extends Error {
  /** 引擎名（用户可见） */
  engineName: string = '';
  /** HTTP 状态码；非 HTTP 失败为 0 */
  statusCode: number = 0;
  /** 请求地址（过长时截断到 200 字符，避免把整段正文写进日志） */
  requestUrl: string = '';
  /** 附加细节（响应片段 / 解析失败原因） */
  detail: string = '';

  constructor(engineName: string, message: string, statusCode: number = 0,
    requestUrl: string = '', detail: string = '') {
    super(`${engineName}: ${message}`);
    this.name = 'TtsEngineError';
    this.engineName = engineName;
    this.statusCode = statusCode;
    this.requestUrl = TtsEngineError.shortUrl(requestUrl);
    this.detail = detail;
  }

  /** url 截断：查询串里往往塞着整段正文（{{speakText}}），不截断会把日志撑爆 */
  static shortUrl(url: string): string {
    if (url.length <= 200) {
      return url;
    }
    return url.substring(0, 200) + '…';
  }
}

/* ══════════════════════════ HTTP 抽象 ══════════════════════════ */

/** 一次合成请求（与具体网络库无关，便于注入假实现做断言） */
export class TtsHttpRequest {
  url: string = '';
  method: string = 'GET';
  headers: Map<string, string> = new Map<string, string>();
  /** POST 体；GET 时为空串 */
  body: string = '';
}

/** 一次合成响应 */
export class TtsHttpResponse {
  statusCode: number = 0;
  ok: boolean = false;
  /** 原始字节（音频或 JSON 文本的 utf-8 字节） */
  bytes: Uint8Array = new Uint8Array(0);
  /** 文本形式（JSON 响应必须有；音频响应留空） */
  text: string = '';
  /** 响应 Content-Type，用于 AUTO 判定 */
  contentType: string = '';
  /** 网络层错误描述（DNS/超时），成功时为空串 */
  error: string = '';
}

/**
 * 网络传输层接口。
 *
 * 单独抽出来是为了：① 纯逻辑可测；② 真机上可以换 HTTP/2、换连接池实现；
 * ③ 单元测试里用假 transport 断言「拼出来的 url / header / body 是否正确」。
 */
export interface TtsTransport {
  send(request: TtsHttpRequest): Promise<TtsHttpResponse>;
}

/* ══════════════════════════ 纯工具 ══════════════════════════ */

/** 模板占位符名 */
export const TTS_PLACEHOLDER_TEXT: string = '{{speakText}}';
/** 显式单次 URL 编码文本（POST body 里需要自己编码的源用，如百度 tex） */
export const TTS_PLACEHOLDER_TEXT_ENCODED: string = '{{speakTextEncoded}}';
/** 显式双重 URL 编码文本（服务端会做两次解码的源，如 Android 版百度 text2audio） */
export const TTS_PLACEHOLDER_TEXT_DOUBLE_ENCODED: string = '{{speakTextDoubleEncoded}}';
export const TTS_PLACEHOLDER_SPEED: string = '{{speakSpeed}}';
export const TTS_PLACEHOLDER_VOICE: string = '{{speakVoice}}';
export const TTS_PLACEHOLDER_SPEED_TIMES: string = '{{speakSpeedTimes}}';
/** 倍速倒数（0.5x→2.00，2.0x→0.50；供 speed 表示「时长倍率」而非播放倍速的接口用） */
export const TTS_PLACEHOLDER_SPEED_INVERSE: string = '{{speakSpeedInverse}}';

/** 源级语速的取值范围（legado HttpTTS.speed 的 0..80 口径） */
export const TTS_SOURCE_SPEED_MIN: number = 0;
export const TTS_SOURCE_SPEED_MAX: number = 80;
/** legado 默认源语速 5 → 倍速 1.0 */
export const TTS_SOURCE_SPEED_DEFAULT: number = 5;

/** base64 解码表：'A'..'Z' 'a'..'z' '0'..'9' '+' '/' */
const B64_ALPHABET: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

/** 百分号编码保留字符（RFC 3986 unreserved） */
const PERCENT_SAFE: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~';

/** 十六进制大写表 */
const HEX_UPPER: string = '0123456789ABCDEF';

/** 模板替换参数（做成 class 而不是裸对象：ArkTS 禁裸字面量赋给 class 类型） */
export class TtsTemplateParams {
  /** 待合成文本 */
  text: string = '';
  /** 音色 */
  voice: string = '';
  /** 出口语速（0..80，见 resolveSpeakSpeed） */
  speakSpeed: number = TTS_SOURCE_SPEED_DEFAULT;
  /** 倍速写法（"1.0" / "1.5"） */
  speedTimes: string = '1.0';
  /** 倍速倒数（两位小数，"1.00" / "0.67" / "2.00"） */
  speedInverse: string = '1.00';
  /** 是否对插入的文本做百分号编码（url 要编码，body 不要） */
  encodeText: boolean = true;
}

/**
 * 模板与编码的纯工具集合。无状态、无 IO，全部可断言。
 */
export class TtsTemplate {

  /** 全量替换（不用 String.replaceAll：旧 ArkTS 运行时没有它） */
  static replaceAll(source: string, needle: string, replacement: string): string {
    if (needle.length === 0) {
      return source;
    }
    let out: string = '';
    let from: number = 0;
    while (true) {
      const at: number = source.indexOf(needle, from);
      if (at < 0) {
        break;
      }
      out += source.substring(from, at) + replacement;
      from = at + needle.length;
    }
    return out + source.substring(from);
  }

  /**
   * 文本 → UTF-8 字节。
   *
   * 为什么不直接用 Codec.utf8Bytes：那要 import @kit.ArkTS，本文件要保持
   * 「零 @kit 依赖」，否则 Node 里跑断言必须桩掉 ArkTS 运行时。
   */
  static utf8Bytes(text: string): Uint8Array {
    const out: number[] = [];
    let i: number = 0;
    const n: number = text.length;
    while (i < n) {
      let cp: number = text.charCodeAt(i);
      i++;
      if (cp >= 0xd800 && cp <= 0xdbff && i < n) {
        const low: number = text.charCodeAt(i);
        if (low >= 0xdc00 && low <= 0xdfff) {
          cp = 0x10000 + ((cp - 0xd800) << 10) + (low - 0xdc00);
          i++;
        }
      }
      if (cp < 0x80) {
        out.push(cp);
      } else if (cp < 0x800) {
        out.push(0xc0 | (cp >> 6), 0x80 | (cp & 0x3f));
      } else if (cp < 0x10000) {
        out.push(0xe0 | (cp >> 12), 0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f));
      } else {
        out.push(0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3f),
          0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f));
      }
    }
    const bytes: Uint8Array = new Uint8Array(out.length);
    for (let k: number = 0; k < out.length; k++) {
      bytes[k] = out[k];
    }
    return bytes;
  }

  /**
   * 只在「字节看起来是 JSON 文本」时解码成字符串，否则返回空串。
   * 用途：按 ARRAY_BUFFER 取回来的响应可能是音频也可能是 JSON，
   * 不能无条件当文本解码（音频会被解成乱码，白占内存）。
   */
  static jsonishDecode(bytes: Uint8Array): string {
    let i: number = 0;
    // 跳过 BOM 与前导空白
    while (i < bytes.length) {
      const b: number = bytes[i];
      if (b === 0x20 || b === 0x09 || b === 0x0a || b === 0x0d) {
        i++;
        continue;
      }
      if (b === 0xef && i + 2 < bytes.length && bytes[i + 1] === 0xbb && bytes[i + 2] === 0xbf) {
        i += 3;
        continue;
      }
      break;
    }
    if (i >= bytes.length) {
      return '';
    }
    const first: number = bytes[i];
    if (first !== 0x7b && first !== 0x5b) {
      return '';
    }
    return TtsBase64.utf8Decode(bytes);
  }

  /** RFC 3986 百分号编码（相当于 encodeURIComponent，但不依赖平台实现） */
  static encodeComponent(text: string): string {
    const bytes: Uint8Array = TtsTemplate.utf8Bytes(text);
    let out: string = '';
    for (let i: number = 0; i < bytes.length; i++) {
      const b: number = bytes[i];
      const ch: string = b < 0x80 ? String.fromCharCode(b) : '';
      if (ch.length === 1 && PERCENT_SAFE.indexOf(ch) >= 0) {
        out += ch;
      } else {
        out += '%' + HEX_UPPER.charAt(b >> 4) + HEX_UPPER.charAt(b & 0x0f);
      }
    }
    return out;
  }

  /** 数值钳制 */
  static clamp(value: number, min: number, max: number): number {
    if (value < min) {
      return min;
    }
    if (value > max) {
      return max;
    }
    return value;
  }

  /**
   * 源语速与用户倍速合成为出口语速。
   *
   * legado 口径：倍速 = (源语速 + 5) / 10（源语速 5 → 1.0 倍）。
   * 所以反向：出口语速 = round(倍速 × 10) - 5。
   * 例：源 5（1.0 倍）+ 用户 1.5 倍 → (5+5)/10 × 1.5 × 10 - 5 = 10。
   */
  static resolveSpeakSpeed(sourceSpeed: number, speedMultiplier: number): number {
    const src: number = TtsTemplate.clamp(
      Math.round(sourceSpeed), TTS_SOURCE_SPEED_MIN, TTS_SOURCE_SPEED_MAX);
    const mul: number = speedMultiplier > 0 ? speedMultiplier : 1;
    const base: number = (src + 5) / 10;
    const out: number = Math.round(base * mul * 10 - 5);
    return TtsTemplate.clamp(out, TTS_SOURCE_SPEED_MIN, TTS_SOURCE_SPEED_MAX);
  }

  /** 倍速 → 一位小数的字符串（"1.0" / "1.5" / "0.8"），给只认浮点的源用 */
  static formatMultiplier(multiplier: number): string {
    const m: number = multiplier > 0 ? multiplier : 1;
    const rounded: number = Math.round(m * 10) / 10;
    const whole: number = Math.floor(rounded);
    const tenth: number = Math.round((rounded - whole) * 10);
    return `${whole}.${tenth}`;
  }

  /**
   * 倍速 → 两位小数的倒数，给把 speed 当「时长倍率」（越大越慢）的源用，如 dds.dui.ai。
   * 本应用朗读倍速 0.5x..2.0x，取倒数正好落在 DUI 接口实测有效区间 0.5..2.0。
   */
  static formatInverseMultiplier(multiplier: number): string {
    const m: number = multiplier > 0 ? multiplier : 1;
    const inv: number = TtsTemplate.clamp(1 / m, 0.5, 2.0);
    const rounded: number = Math.round(inv * 100) / 100;
    const whole: number = Math.floor(rounded);
    const frac: number = Math.round((rounded - whole) * 100);
    return `${whole}.${frac < 10 ? '0' : ''}${frac}`;
  }

  /** 按参数替换模板里的全部占位符 */
  static apply(template: string, params: TtsTemplateParams): string {
    // 显式编码占位符不受 encodeText 影响：URL 与 POST body 里都能精确控制编码次数。
    // 百度 text2audio 的 tex 服务端解码两次，Android 版规则用双重 java.encodeURI，
    // 本工程导入后落到 {{speakTextDoubleEncoded}}，在 POST body 里也能正确合成。
    const once: string = TtsTemplate.encodeComponent(params.text);
    const twice: string = TtsTemplate.encodeComponent(once);
    let out: string = TtsTemplate.replaceAll(template, TTS_PLACEHOLDER_TEXT_DOUBLE_ENCODED, twice);
    out = TtsTemplate.replaceAll(out, TTS_PLACEHOLDER_TEXT_ENCODED, once);
    const inserted: string = params.encodeText ? once : params.text;
    out = TtsTemplate.replaceAll(out, TTS_PLACEHOLDER_TEXT, inserted);
    out = TtsTemplate.replaceAll(out, TTS_PLACEHOLDER_SPEED_TIMES, params.speedTimes);
    out = TtsTemplate.replaceAll(out, TTS_PLACEHOLDER_SPEED_INVERSE, params.speedInverse);
    out = TtsTemplate.replaceAll(out, TTS_PLACEHOLDER_SPEED, `${params.speakSpeed}`);
    out = TtsTemplate.replaceAll(out, TTS_PLACEHOLDER_VOICE, params.voice);
    return out;
  }

  /** 模板里是否含文本占位符（url 与 body 都查：有的源只从 POST body 取文本） */
  static containsTextPlaceholder(template: string): boolean {
    return template.indexOf(TTS_PLACEHOLDER_TEXT) >= 0
      || template.indexOf(TTS_PLACEHOLDER_TEXT_ENCODED) >= 0
      || template.indexOf(TTS_PLACEHOLDER_TEXT_DOUBLE_ENCODED) >= 0;
  }

  /**
   * 解析 header 字段。两种写法都认（legado 的 httpTTS 源两种都存过）：
   *   ① JSON 对象：{"User-Agent":"Mozilla/5.0","Authorization":"Bearer x"}
   *   ② 逐行 key: value（`;` 或换行分隔）
   * 解析失败抛 TtsEngineError（带引擎名），不静默返回空 header ——
   * header 为空会导致 401/403，表现成「引擎不工作」，比直接报错难查。
   */
  static parseHeader(headerText: string, engineName: string): Map<string, string> {
    const headers: Map<string, string> = new Map<string, string>();
    const text: string = headerText === undefined || headerText === null ? '' : headerText.trim();
    if (text.length === 0) {
      return headers;
    }
    if (text.charAt(0) === '{') {
      const parsed: JsonResult = JsonUtils.safeParse(text);
      if (!parsed.ok) {
        throw new TtsEngineError(engineName, 'header 不是合法 JSON', 0, '', parsed.error);
      }
      const obj: Record<string, ESObject> | null = JsonUtils.parseObject(text);
      if (obj === null) {
        throw new TtsEngineError(engineName, 'header 必须是 JSON 对象', 0, '', text.substring(0, 80));
      }
      const keys: string[] = Object.keys(obj);
      for (let i: number = 0; i < keys.length; i++) {
        const key: string = keys[i].trim();
        if (key.length === 0) {
          continue;
        }
        headers.set(key, JsonUtils.getString(obj, keys[i], ''));
      }
      return headers;
    }
    const lines: string[] = text.split('\n');
    for (let i: number = 0; i < lines.length; i++) {
      const parts: string[] = lines[i].split(';');
      for (let k: number = 0; k < parts.length; k++) {
        const line: string = parts[k].trim();
        if (line.length === 0) {
          continue;
        }
        const colon: number = line.indexOf(':');
        if (colon <= 0) {
          continue;
        }
        headers.set(line.substring(0, colon).trim(), line.substring(colon + 1).trim());
      }
    }
    return headers;
  }

  /** JSON 字符串字面量（含转义）；自己拼而不靠 JSON.stringify 是为了字段顺序稳定、断言可复现 */
  static jsonString(value: string): string {
    let out: string = '"';
    for (let i: number = 0; i < value.length; i++) {
      const ch: string = value.charAt(i);
      const code: number = value.charCodeAt(i);
      if (ch === '"') {
        out += '\\"';
      } else if (ch === '\\') {
        out += '\\\\';
      } else if (ch === '\n') {
        out += '\\n';
      } else if (ch === '\r') {
        out += '\\r';
      } else if (ch === '\t') {
        out += '\\t';
      } else if (code < 0x20) {
        out += '\\u' + HEX_UPPER.charAt((code >> 12) & 0x0f) + HEX_UPPER.charAt((code >> 8) & 0x0f)
          + HEX_UPPER.charAt((code >> 4) & 0x0f) + HEX_UPPER.charAt(code & 0x0f);
      } else {
        out += ch;
      }
    }
    return out + '"';
  }

  /** XML/SSML 转义（Azure 系走 SSML） */
  static escapeXml(text: string): string {
    let out: string = TtsTemplate.replaceAll(text, '&', '&amp;');
    out = TtsTemplate.replaceAll(out, '<', '&lt;');
    out = TtsTemplate.replaceAll(out, '>', '&gt;');
    out = TtsTemplate.replaceAll(out, '"', '&quot;');
    return TtsTemplate.replaceAll(out, '\'', '&apos;');
  }
}

/**
 * base64 解码（纯实现）。
 * 兼容：`data:audio/mp3;base64,xxxx` 前缀、换行/空格、url-safe 的 '-' '_'。
 */
export class TtsBase64 {

  /** UTF-8 字节 → 字符串（错误的字节产出替换字符 U+FFFD，不抛） */
  static utf8Decode(bytes: Uint8Array): string {
    let out: string = '';
    let i: number = 0;
    while (i < bytes.length) {
      const b0: number = bytes[i];
      if (b0 < 0x80) {
        out += String.fromCharCode(b0);
        i++;
        continue;
      }
      let need: number = 0;
      let cp: number = 0;
      if ((b0 & 0xe0) === 0xc0) {
        need = 1;
        cp = b0 & 0x1f;
      } else if ((b0 & 0xf0) === 0xe0) {
        need = 2;
        cp = b0 & 0x0f;
      } else if ((b0 & 0xf8) === 0xf0) {
        need = 3;
        cp = b0 & 0x07;
      } else {
        out += '\ufffd';
        i++;
        continue;
      }
      if (i + need >= bytes.length) {
        out += '\ufffd';
        break;
      }
      let okByte: boolean = true;
      for (let k: number = 1; k <= need; k++) {
        const bk: number = bytes[i + k];
        if ((bk & 0xc0) !== 0x80) {
          okByte = false;
          break;
        }
        cp = (cp << 6) | (bk & 0x3f);
      }
      if (!okByte) {
        out += '\ufffd';
        i++;
        continue;
      }
      i += need + 1;
      if (cp > 0xffff) {
        const v: number = cp - 0x10000;
        out += String.fromCharCode(0xd800 + (v >> 10), 0xdc00 + (v & 0x3ff));
      } else {
        out += String.fromCharCode(cp);
      }
    }
    return out;
  }

  static decode(text: string): Uint8Array {
    let body: string = text === undefined || text === null ? '' : text;
    const marker: number = body.indexOf('base64,');
    if (body.startsWith('data:') && marker > 0) {
      body = body.substring(marker + 7);
    }
    const clean: string[] = [];
    for (let i: number = 0; i < body.length; i++) {
      const ch: string = body.charAt(i);
      if (ch === '\n' || ch === '\r' || ch === ' ' || ch === '\t') {
        continue;
      }
      clean.push(ch === '-' ? '+' : (ch === '_' ? '/' : ch));
    }
    const out: number[] = [];
    let buffer: number = 0;
    let bits: number = 0;
    for (let i: number = 0; i < clean.length; i++) {
      const ch: string = clean[i];
      if (ch === '=') {
        break;
      }
      const v: number = B64_ALPHABET.indexOf(ch);
      if (v < 0) {
        continue;
      }
      buffer = (buffer << 6) | v;
      bits += 6;
      if (bits >= 8) {
        bits -= 8;
        out.push((buffer >> bits) & 0xff);
      }
    }
    const bytes: Uint8Array = new Uint8Array(out.length);
    for (let k: number = 0; k < out.length; k++) {
      bytes[k] = out[k];
    }
    return bytes;
  }
}

/** Uint8Array → 独立 ArrayBuffer（不复用底层 buffer，避免把整块池内存交出去） */
export function bytesToArrayBuffer(bytes: Uint8Array): ArrayBuffer {
  const copy: Uint8Array = new Uint8Array(bytes.length);
  copy.set(bytes);
  return copy.buffer;
}

/* ══════════════════════════ HTTP TTS 引擎 ══════════════════════════ */

/**
 * httpTTS 源配置（对应 core/HttpTTS 实体的朗读相关字段）。
 *
 * 单独定义一份，是因为 `core/` 层不能改、而合成只需要这几个字段；
 * 装配处（Controller 的注入方）从实体里抄一遍即可，字段名保持一致。
 */
export class HttpTtsProfile {
  /** 引擎标识，进缓存 key；建议 `httpTts:<id>`，与 legado BaseSource.getKey() 对齐 */
  engineKey: string = '';
  /** 引擎名（错误信息与设置页展示） */
  name: string = 'HTTP TTS';
  /** url 模板，必须含 {{speakText}}（可含 {{speakSpeed}} / {{speakVoice}} / {{speakSpeedTimes}}） */
  urlTemplate: string = '';
  /** 请求方法：GET / POST */
  method: string = 'GET';
  /** header 配置（JSON 对象或多行 key: value） */
  headerText: string = '';
  /** POST 体模板；为空表示不发 body */
  bodyTemplate: string = '';
  /** 源声明的返回类型（audio/mpeg 等）；留空则按响应推断 */
  contentType: string = '';
  /** 源级语速 0..80（legado HttpTTS.speed，默认 5 = 1 倍） */
  sourceSpeed: number = TTS_SOURCE_SPEED_DEFAULT;
  /** 响应格式；AUTO 时按 contentType/正文推断 */
  responseFormat: TtsResponseFormat = TtsResponseFormat.AUTO;
  /** BASE64_JSON 模式下取音频的字段路径，如 `data` / `data.audio` */
  audioJsonField: string = 'data';
}

/**
 * httpTTS 引擎：URL 模板 + header + 返回格式。
 *
 * 每次 `synthesize` 只做三件事：拼请求（纯）→ 发请求（注入）→ 解码响应（纯）。
 * 因此「拼出来的 url 长什么样」「状态码怎么变成异常」都能单独断言。
 */
export class HttpTtsEngine implements TtsEngine {
  private profile: HttpTtsProfile;
  private transport: TtsTransport;

  constructor(profile: HttpTtsProfile, transport: TtsTransport) {
    this.profile = profile;
    this.transport = transport;
  }

  info(): TtsEngineInfo {
    return new TtsEngineInfo(this.profile.engineKey, this.profile.name, TtsEngineKind.HTTP);
  }

  async synthesize(text: string, voice: string, speed: number): Promise<ArrayBuffer> {
    const request: TtsHttpRequest = HttpTtsEngine.prepareRequest(this.profile, text, voice, speed);
    if (text.trim().length === 0) {
      throw new TtsEngineError(this.profile.name, '待合成文本为空', 0, request.url);
    }
    const response: TtsHttpResponse = await this.transport.send(request);
    return HttpTtsEngine.decodeResponse(this.profile, response);
  }

  /** 拼请求（纯函数，供断言）：url 模板替换 + header 解析 + body 模板替换 */
  static prepareRequest(profile: HttpTtsProfile, text: string, voice: string,
    speed: number): TtsHttpRequest {
    if (profile.urlTemplate.trim().length === 0) {
      throw new TtsEngineError(profile.name, 'url 模板为空', 0, '');
    }
    if (!TtsTemplate.containsTextPlaceholder(profile.urlTemplate)
      && !TtsTemplate.containsTextPlaceholder(profile.bodyTemplate)) {
      throw new TtsEngineError(profile.name,
        'url 与 body 模板都缺少 {{speakText}} 占位符，无法合成', 0, profile.urlTemplate);
    }
    const params: TtsTemplateParams = new TtsTemplateParams();
    params.text = text;
    params.voice = voice;
    params.speakSpeed = TtsTemplate.resolveSpeakSpeed(profile.sourceSpeed, speed);
    params.speedTimes = TtsTemplate.formatMultiplier(speed);
    params.speedInverse = TtsTemplate.formatInverseMultiplier(speed);

    const request: TtsHttpRequest = new TtsHttpRequest();
    params.encodeText = true;
    request.url = TtsTemplate.apply(profile.urlTemplate, params);
    request.method = profile.method.trim().toUpperCase();
    if (request.method.length === 0) {
      request.method = 'GET';
    }
    request.headers = TtsTemplate.parseHeader(profile.headerText, profile.name);
    if (profile.bodyTemplate.trim().length > 0) {
      const bodyParams: TtsTemplateParams = new TtsTemplateParams();
      bodyParams.text = text;
      bodyParams.voice = voice;
      bodyParams.speakSpeed = params.speakSpeed;
      bodyParams.speedTimes = params.speedTimes;
      bodyParams.speedInverse = params.speedInverse;
      bodyParams.encodeText = false;
      request.body = TtsTemplate.apply(profile.bodyTemplate, bodyParams);
    } else if (request.method === 'POST' && TtsTemplate.containsTextPlaceholder(profile.urlTemplate)) {
      // POST 但没配 body：把文本放 body 里（不少源就是这样，url 只带参数）
      request.body = text;
    }
    return request;
  }

  /** 响应 → 音频字节（纯函数，供断言）；任何异常情况都抛带上下文的错 */
  static decodeResponse(profile: HttpTtsProfile, response: TtsHttpResponse): ArrayBuffer {
    if (response.error.length > 0) {
      throw new TtsEngineError(profile.name, '网络请求失败', 0, '', response.error);
    }
    if (!response.ok || response.statusCode < 200 || response.statusCode >= 300) {
      const snippet: string = response.text.length > 0
        ? response.text.substring(0, 120) : `(${response.bytes.length} 字节)`;
      throw new TtsEngineError(profile.name, `HTTP 状态码 ${response.statusCode}`,
        response.statusCode, '', snippet);
    }
    const format: TtsResponseFormat = HttpTtsEngine.resolveFormat(profile, response);
    if (format === TtsResponseFormat.BASE64_JSON) {
      let jsonText: string = response.text;
      if (jsonText.length === 0 && response.bytes.length > 0) {
        jsonText = TtsBase64.utf8Decode(response.bytes);
      }
      if (jsonText.trim().length === 0) {
        throw new TtsEngineError(profile.name, '响应为空（期望 JSON+base64）',
          response.statusCode, '');
      }
      const parsed: JsonResult = JsonUtils.safeParse(jsonText);
      if (!parsed.ok) {
        throw new TtsEngineError(profile.name, '响应不是合法 JSON', response.statusCode, '',
          jsonText.substring(0, 120));
      }
      const b64: string = JsonUtils.getStringAt(parsed.value, profile.audioJsonField, '');
      if (b64.length === 0) {
        throw new TtsEngineError(profile.name,
          `响应 JSON 里没有音频字段 ${profile.audioJsonField}`, response.statusCode, '',
          jsonText.substring(0, 120));
      }
      const audio: Uint8Array = TtsBase64.decode(b64);
      if (audio.length === 0) {
        throw new TtsEngineError(profile.name, 'base64 音频解码后为空', response.statusCode, '');
      }
      return bytesToArrayBuffer(audio);
    }
    if (response.bytes.length === 0) {
      throw new TtsEngineError(profile.name, '响应为空（期望音频字节）', response.statusCode, '');
    }
    return bytesToArrayBuffer(response.bytes);
  }

  /** 决定按裸音频还是 JSON+base64 解析 */
  static resolveFormat(profile: HttpTtsProfile, response: TtsHttpResponse): TtsResponseFormat {
    if (profile.responseFormat !== TtsResponseFormat.AUTO) {
      return profile.responseFormat;
    }
    const contentType: string = profile.contentType.length > 0
      ? profile.contentType : response.contentType;
    const lower: string = contentType.toLowerCase();
    if (lower.indexOf('json') >= 0) {
      return TtsResponseFormat.BASE64_JSON;
    }
    if (response.text.length > 0 && response.text.trim().charAt(0) === '{') {
      return TtsResponseFormat.BASE64_JSON;
    }
    return TtsResponseFormat.RAW;
  }
}

/* ══════════════════════════ 云端 TTS 引擎 ══════════════════════════ */

/**
 * 云端引擎配置（对应 core/CloudTtsEngineEntity）。
 * 与 httpTTS 的差别：没有 url 模板，url 由 provider + baseUrl 拼；鉴权走 apiKey。
 */
export class CloudTtsProfile {
  /** 引擎标识，进缓存 key；建议 `cloud:<id>` */
  engineKey: string = '';
  /** 引擎名 */
  name: string = 'Cloud TTS';
  /** 厂商标识 */
  provider: CloudTtsProvider = CloudTtsProvider.OPENAI_SPEECH;
  /** 服务前缀，如 https://api.openai.com/v1 */
  baseUrl: string = '';
  /** API Key（OpenAI 类放 Authorization，Azure 放 Ocp-Apim-Subscription-Key） */
  apiKey: string = '';
  /** Secret Key（火山/阿里云等双密钥厂商） */
  secretKey: string = '';
  /** 区域（Azure/AWS 等） */
  region: string = '';
  /** App ID（火山/阿里云等） */
  appId: string = '';
  /** 模型名 */
  model: string = '';
  /** 音频格式（mp3 / wav / pcm），决定请求里的 response_format */
  audioFormat: string = 'mp3';
  /** 语言，SSML 的 xml:lang */
  language: string = 'zh-CN';
}

/**
 * 云端引擎：与 HttpTtsEngine 同样的「拼请求 → 发请求 → 解码」三段式，
 * 但请求由 provider 决定（OpenAI JSON / Azure SSML / 通用 JSON）。
 */
export class CloudTtsEngine implements TtsEngine {
  private profile: CloudTtsProfile;
  private transport: TtsTransport;

  constructor(profile: CloudTtsProfile, transport: TtsTransport) {
    this.profile = profile;
    this.transport = transport;
  }

  info(): TtsEngineInfo {
    return new TtsEngineInfo(this.profile.engineKey, this.profile.name, TtsEngineKind.CLOUD);
  }

  async synthesize(text: string, voice: string, speed: number): Promise<ArrayBuffer> {
    const hasApiKey: boolean = this.profile.apiKey.trim().length > 0;
    const hasSecretPair: boolean = this.profile.secretKey.trim().length > 0
      && this.profile.appId.trim().length > 0;
    if (!hasApiKey && !hasSecretPair) {
      throw new TtsEngineError(this.profile.name, '未配置 API Key 或 Secret Key + App ID', 0,
        this.profile.baseUrl);
    }
    if (text.trim().length === 0) {
      throw new TtsEngineError(this.profile.name, '待合成文本为空', 0, this.profile.baseUrl);
    }
    const request: TtsHttpRequest = CloudTtsEngine.prepareRequest(this.profile, text, voice, speed);
    const response: TtsHttpResponse = await this.transport.send(request);
    return CloudTtsEngine.decodeResponse(this.profile, request, response);
  }

  /** provider → 请求风格 */
  static styleOf(provider: CloudTtsProvider): CloudTtsRequestStyle {
    if (provider === CloudTtsProvider.AZURE_SPEECH) {
      return CloudTtsRequestStyle.AZURE_SSML;
    }
    if (provider === CloudTtsProvider.OPENAI_SPEECH) {
      return CloudTtsRequestStyle.OPENAI_JSON;
    }
    return CloudTtsRequestStyle.GENERIC_JSON;
  }

  /** 去掉结尾多余的 '/'，避免拼出双斜杠（有的网关会 404） */
  static trimBase(baseUrl: string): string {
    let base: string = baseUrl.trim();
    while (base.length > 1 && base.charAt(base.length - 1) === '/') {
      base = base.substring(0, base.length - 1);
    }
    return base;
  }

  /** 首选鉴权 key：apiKey 为空时用 secretKey 兜底 */
  static authKeyOf(profile: CloudTtsProfile): string {
    return profile.apiKey.trim().length > 0 ? profile.apiKey.trim() : profile.secretKey.trim();
  }

  /** 拼请求（纯函数，供断言） */
  static prepareRequest(profile: CloudTtsProfile, text: string, voice: string,
    speed: number): TtsHttpRequest {
    const style: CloudTtsRequestStyle = CloudTtsEngine.styleOf(profile.provider);
    const base: string = CloudTtsEngine.trimBase(profile.baseUrl);
    if (base.length === 0) {
      throw new TtsEngineError(profile.name, 'baseUrl 为空', 0, '');
    }
    const request: TtsHttpRequest = new TtsHttpRequest();
    request.method = 'POST';
    const authKey: string = CloudTtsEngine.authKeyOf(profile);
    const format: string = profile.audioFormat.length > 0 ? profile.audioFormat : 'mp3';

    if (style === CloudTtsRequestStyle.OPENAI_JSON) {
      request.url = base + '/audio/speech';
      request.headers.set('Content-Type', 'application/json');
      request.headers.set('Authorization', 'Bearer ' + authKey);
      // OpenAI 的 speed 合法区间是 0.25..4.0
      const clampedSpeed: number = TtsTemplate.clamp(speed > 0 ? speed : 1, 0.25, 4);
      request.body = '{'
        + '"model":' + TtsTemplate.jsonString(profile.model)
        + ',"input":' + TtsTemplate.jsonString(text)
        + ',"voice":' + TtsTemplate.jsonString(voice)
        + ',"speed":' + TtsTemplate.formatMultiplier(clampedSpeed)
        + ',"response_format":' + TtsTemplate.jsonString(format)
        + '}';
      return request;
    }

    if (style === CloudTtsRequestStyle.AZURE_SSML) {
      request.url = base + '/cognitiveservices/v1';
      request.headers.set('Content-Type', 'application/ssml+xml');
      request.headers.set('Ocp-Apim-Subscription-Key', authKey);
      if (profile.region.trim().length > 0) {
        request.headers.set('Ocp-Apim-Subscription-Region', profile.region.trim());
      }
      request.headers.set('X-Microsoft-OutputFormat', 'audio-24khz-48kbitrate-mono-mp3');
      // prosody rate 用百分比：1.5 倍 → +50%，0.8 倍 → -20%
      const percent: number = Math.round(((speed > 0 ? speed : 1) - 1) * 100);
      const rateText: string = (percent >= 0 ? '+' : '') + `${percent}` + '%';
      const lang: string = profile.language.length > 0 ? profile.language : 'zh-CN';
      request.body = `<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="${lang}">`
        + `<voice name="${TtsTemplate.escapeXml(voice)}">`
        + `<prosody rate="${rateText}">${TtsTemplate.escapeXml(text)}</prosody>`
        + '</voice></speak>';
      return request;
    }

    // 通用 JSON：字段名按厂商约定（text/voice/speed/format/model），响应里是 base64 音频
    request.url = base + '/tts';
    request.headers.set('Content-Type', 'application/json');
    request.headers.set('Authorization', 'Bearer ' + authKey);
    if (profile.appId.trim().length > 0) {
      request.headers.set('X-App-Id', profile.appId.trim());
    }
    if (profile.secretKey.trim().length > 0) {
      request.headers.set('X-Secret-Key', profile.secretKey.trim());
    }
    if (profile.region.trim().length > 0) {
      request.headers.set('X-Region', profile.region.trim());
    }
    let body: string = '{'
      + '"model":' + TtsTemplate.jsonString(profile.model)
      + ',"text":' + TtsTemplate.jsonString(text)
      + ',"voice":' + TtsTemplate.jsonString(voice)
      + ',"speed":' + TtsTemplate.formatMultiplier(speed > 0 ? speed : 1)
      + ',"format":' + TtsTemplate.jsonString(format);
    // 双密钥/区域/应用 id 透传给需要它们的厂商（云端引擎字段不能只存不发）
    if (profile.appId.trim().length > 0) {
      body += ',"appId":' + TtsTemplate.jsonString(profile.appId.trim());
    }
    if (profile.secretKey.trim().length > 0) {
      body += ',"secretKey":' + TtsTemplate.jsonString(profile.secretKey.trim());
    }
    if (profile.region.trim().length > 0) {
      body += ',"region":' + TtsTemplate.jsonString(profile.region.trim());
    }
    request.body = body + '}';
    return request;
  }

  /** 响应 → 音频字节。云端响应可能是裸音频，也可能是 JSON+base64，两种都接 */
  static decodeResponse(profile: CloudTtsProfile, request: TtsHttpRequest,
    response: TtsHttpResponse): ArrayBuffer {
    if (response.error.length > 0) {
      throw new TtsEngineError(profile.name, '网络请求失败', 0, request.url, response.error);
    }
    if (!response.ok || response.statusCode < 200 || response.statusCode >= 300) {
      const snippet: string = response.text.length > 0
        ? response.text.substring(0, 120) : `(${response.bytes.length} 字节)`;
      throw new TtsEngineError(profile.name, `HTTP 状态码 ${response.statusCode}`,
        response.statusCode, request.url, snippet);
    }
    const lower: string = response.contentType.toLowerCase();
    const looksJson: boolean = lower.indexOf('json') >= 0
      || (response.text.length > 0 && response.text.trim().charAt(0) === '{');
    if (looksJson) {
      const jsonText: string = response.text.length > 0
        ? response.text : TtsBase64.utf8Decode(response.bytes);
      const parsed: JsonResult = JsonUtils.safeParse(jsonText);
      if (!parsed.ok) {
        throw new TtsEngineError(profile.name, '响应不是合法 JSON', response.statusCode,
          request.url, jsonText.substring(0, 120));
      }
      const b64: string = CloudTtsEngine.extractBase64(parsed.value, profile.provider);
      if (b64.length === 0) {
        throw new TtsEngineError(profile.name, '响应 JSON 里没有音频字段',
          response.statusCode, request.url, jsonText.substring(0, 120));
      }
      return bytesToArrayBuffer(TtsBase64.decode(b64));
    }
    if (response.bytes.length === 0) {
      throw new TtsEngineError(profile.name, '响应为空（期望音频字节）', response.statusCode,
        request.url);
    }
    return bytesToArrayBuffer(response.bytes);
  }

  /** 各家的 base64 音频字段路径不一样，按 provider 取；取不到再兜底几个常见路径 */
  static extractBase64(root: ESObject, provider: CloudTtsProvider): string {
    const candidates: string[] = [];
    if (provider === CloudTtsProvider.GEMINI_TTS) {
      candidates.push('candidates[0].content.parts[0].inlineData.data');
    }
    if (provider === CloudTtsProvider.VOLCENGINE) {
      candidates.push('data');
    }
    candidates.push('data', 'audio', 'audio_content', 'data.audio', 'result.data', 'output.audio');
    for (let i: number = 0; i < candidates.length; i++) {
      const value: string = JsonUtils.getStringAt(root, candidates[i], '');
      if (value.length > 0) {
        return value;
      }
    }
    return '';
  }
}
