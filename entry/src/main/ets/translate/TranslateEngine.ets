/**
 * 翻译引擎抽象 + 内置实现（Google 免费 gtx 接口 / 彩云小译）
 *
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/data/repository/translation/GoogleTranslateClient.kt
 *     → GoogleTranslateEngine（同一个 `translate_a/single?client=gtx` 免费端点）
 *   · app/src/main/java/io/legado/app/domain/model/TranslationConstants.kt
 *     → LANG_* / TARGET_LANGUAGES / TRANSLATE_ENGINE_* 常量
 *     （上游还有 openai / app_ai 两个 provider，属 AI 任务，归 ai/ 目录，本文件只做「免费 + 可选第三方」引擎）
 *
 * 差异：
 *   1. OkHttp → net/HttpClient（限流、重试、字符集解码都在那一层，这里只管组 URL + 解析响应）
 *   2. 上游 GoogleTranslateClient 只有一个 targetLanguage 参数、源语言恒为 auto；
 *      这里按任务要求把 from/to 都显式传下来（`sl` 为空/auto/unknown 时回落 auto，与上游等价）
 *   3. 「语言自动识别」是新增的纯函数 detectLanguage()：上游靠 gtx 服务端识别，
 *      但**分块数量、要不要翻**这类决策必须在本地就能定，不能等一次网络往返
 *   4. 彩云小译（可选引擎）：官方 REST 接口，需要用户自备 token。没 token 时构造得出、
 *      调用时报明确错误（不静默返回原文，否则用户会以为「翻好了没变化」）
 *
 * 与 UI 无关、方法名不叫 build；引擎不做切块、不做缓存、不做并发 —— 那些是
 * TranslateBatcher / TranslateCache 的职责，这里保持「一次调用 = 一次请求」。
 */

import { Codec } from '../utils/Codec';
import { JsonUtils } from '../utils/JsonUtils';
import { HttpClient, StrResponse } from '../net/HttpClient';

/* ══════════════════════════ 常量 ══════════════════════════ */

/** 引擎名（与 legado TranslationConstants.PROVIDER_GOOGLE 的取值一致） */
export const TRANSLATE_ENGINE_GOOGLE: string = 'google';
/** 引擎名（上游没有彩云引擎，这里按「可选第三方」新加） */
export const TRANSLATE_ENGINE_CAIYUN: string = 'caiyun';

/** Google 免费 gtx 端点（上游 GoogleTranslateClient 用的同一个） */
export const GOOGLE_GTX_ENDPOINT: string = 'https://translate.googleapis.com/translate_a/single';

/** 彩云小译翻译端点 */
export const CAIYUN_ENDPOINT: string = 'https://api.interpreter.caiyunai.com/v1/translator';

/**
 * 单次请求的字符上限。
 * Google gtx 是 GET，查询串在 URL 里：浏览器/代理常见 8 KB 上限，UTF-8 中文 3 字节/字，
 * 1200 字约 3.6 KB，留足余量（这也是 TranslateBatcher 默认 1200 的来源之一）。
 */
export const GOOGLE_MAX_CHARS_PER_REQUEST: number = 1800;

/**
 * MyMemory（https://mymemory.translated.net）—— 免 key、国内可直连。
 *
 * 加它是因为 Google gtx 在国内连不通：实测 `translate.googleapis.com` 直接超时，
 * 而整条调用链又没有超时保护，点「翻译本章」就永远停在「翻译中…」。
 * 这个接口返回 {"responseData":{"translatedText":"..."},...}，
 * 单次免费额度很小，所以 maxCharsPerRequest 压到 400（由 Batcher 切块兜住）。
 */
export const TRANSLATE_ENGINE_MYMEMORY: string = 'mymemory';
export const MYMEMORY_ENDPOINT: string = 'https://api.mymemory.translated.net/get';
export const MYMEMORY_MAX_CHARS_PER_REQUEST: number = 400;

/**
 * 有道翻译开放 demo 接口（免 key、国内直连、能吃长文本）—— 默认引擎。
 *
 * 为什么不用 Google：gtx 国内连不通，且调用链无超时，点翻译会永远停在「翻译中」。
 * 为什么不用 MyMemory：实测长文本会被截断（300 字的输入只回了开头几个词），
 * 翻整章等于丢内容。有道这个 demo 接口整段都能翻出来，返回结构也简单：
 * {"errorCode":0,"translation":["译文"],...}，语言码要 zh-CHS 而不是 zh。
 */
export const TRANSLATE_ENGINE_YOUDAO: string = 'youdao';
export const YOUDAO_ENDPOINT: string = 'https://aidemo.youdao.com/trans';
export const YOUDAO_MAX_CHARS_PER_REQUEST: number = 1500;

/** 彩云小译上限（官方文档 5000 字以内；取 4500 留余量） */
export const CAIYUN_MAX_CHARS_PER_REQUEST: number = 4500;

/** 语言代码 */
export const LANG_AUTO: string = 'auto';
export const LANG_ZH: string = 'zh';
export const LANG_EN: string = 'en';
export const LANG_JA: string = 'ja';
export const LANG_KO: string = 'ko';
export const LANG_RU: string = 'ru';
/** 识别不出来（纯数字、纯标点、空串） */
export const LANG_UNKNOWN: string = 'unknown';

/* ══════════════════════════ 引擎接口 ══════════════════════════ */

/**
 * 翻译引擎：一次调用翻一段文本。
 *
 * 刻意保持极窄：不带重试、不带缓存、不带切块——那三件事必须对所有引擎一致，
 * 放在 TranslateBatcher 里做一次，比每个引擎各抄一遍可靠。
 */
export interface TranslateEngine {
  /** 引擎标识（配置里存的值） */
  name: string;
  /**
   * 翻译一段文本。
   * @param text 待翻文本（调用方保证已 trim 且不超 maxCharsPerRequest）
   * @param from 源语言；'' / 'auto' / 'unknown' 均视为自动
   * @param to 目标语言
   * @returns 译文（非空）；失败必须 **throw**，不要返回空串——空串会被上层当成「翻成空」丢掉内容
   */
  translate(text: string, from: string, to: string): Promise<string>;
  /** 单次请求可接受的字符上限；undefined = 不限制 */
  maxCharsPerRequest?: number;
}

/** 语言选项（配置页用） */
export interface LangOption {
  code: string;
  label: string;
}

/** 目标语言表（对齐 legado TranslationConstants.targetLanguages 的常用子集 + ja/ko） */
export const TARGET_LANGUAGES: LangOption[] = [
  { code: LANG_ZH, label: '简体中文' },
  { code: LANG_EN, label: 'English' },
  { code: LANG_JA, label: '日本語' },
  { code: LANG_KO, label: '한국어' },
  { code: LANG_RU, label: 'Русский' }
];

/* ══════════════════════════ 语言识别（纯函数） ══════════════════════════ */

/** 各字符类别的计数 */
export interface TextStats {
  /** 汉字（CJK 统一表意文字，含扩展 A） */
  han: number;
  /** 假名（平假名 + 片假名 + 半角片假名） */
  kana: number;
  /** 谚文 */
  hangul: number;
  /** 拉丁字母 */
  latin: number;
  /** 西里尔字母 */
  cyrillic: number;
  /** 数字（半角 + 全角） */
  digit: number;
  /** 其他可见字符（标点、符号等） */
  other: number;
}

function isHanCode(c: number): boolean {
  return (c >= 0x4e00 && c <= 0x9fff) || (c >= 0x3400 && c <= 0x4dbf) || (c >= 0xf900 && c <= 0xfaff);
}

function isKanaCode(c: number): boolean {
  return (c >= 0x3040 && c <= 0x309f) || (c >= 0x30a0 && c <= 0x30ff)
    || (c >= 0xff66 && c <= 0xff9d) || (c >= 0x31f0 && c <= 0x31ff);
}

function isHangulCode(c: number): boolean {
  return (c >= 0xac00 && c <= 0xd7af) || (c >= 0x1100 && c <= 0x11ff) || (c >= 0x3130 && c <= 0x318f);
}

function isCyrillicCode(c: number): boolean {
  return (c >= 0x0400 && c <= 0x04ff) || (c >= 0x0500 && c <= 0x052f);
}

function isLatinCode(c: number): boolean {
  return (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a)
    || (c >= 0x00c0 && c <= 0x024f) || (c >= 0x1e00 && c <= 0x1eff);
}

function isDigitCode(c: number): boolean {
  return (c >= 0x30 && c <= 0x39) || (c >= 0xff10 && c <= 0xff19);
}

/** 统计各类字符数量（跳过空白） */
export function analyzeText(text: string): TextStats {
  const stats: TextStats = {
    han: 0, kana: 0, hangul: 0, latin: 0, cyrillic: 0, digit: 0, other: 0
  };
  if (text.length === 0) {
    return stats;
  }
  for (let i = 0; i < text.length; i++) {
    let c: number = text.charCodeAt(i);
    // 代理对：整体跳过（emoji 之类，不参与语言判定）
    if (c >= 0xd800 && c <= 0xdbff) {
      i++;
      stats.other++;
      continue;
    }
    if (c === 0x20 || c === 0x09 || c === 0x0a || c === 0x0d || c === 0x00a0 || c === 0x3000) {
      continue;
    }
    if (isHanCode(c)) {
      stats.han++;
    } else if (isKanaCode(c)) {
      stats.kana++;
    } else if (isHangulCode(c)) {
      stats.hangul++;
    } else if (isCyrillicCode(c)) {
      stats.cyrillic++;
    } else if (isLatinCode(c)) {
      stats.latin++;
    } else if (isDigitCode(c)) {
      stats.digit++;
    } else {
      stats.other++;
    }
  }
  return stats;
}

/** 字母类字符总数（汉字算字母：它是「有语义的内容字符」，不该被当成标点） */
export function letterCount(stats: TextStats): number {
  return stats.han + stats.kana + stats.hangul + stats.latin + stats.cyrillic;
}

/**
 * 粗粒度语言识别：中文 / 英文 / 日文（+ 韩文、俄文兜底）。
 *
 * 判定顺序（顺序本身就是规则，别调换）：
 *   1. 没有内容字符 → unknown（纯数字 / 纯标点 / 空串，**不该送去翻译**）
 *   2. 出现假名 → ja。日语正文必然含假名；含汉字无假名的一律按中文处理（这是本项目的取舍）
 *   3. 谚文过半 → ko
 *   4. 西里尔过半 → ru
 *   5. 只有汉字 → zh；只有拉丁 → en
 *   6. 汉字与拉丁混排：汉字占比 ≥ 50% → zh，否则 en
 *
 * 注意：它只用来做「本地方向决策」，不替代服务端识别（Google 的 sl=auto 才是权威）。
 */
export function detectLanguage(text: string): string {
  const stats: TextStats = analyzeText(text);
  const letters: number = letterCount(stats);
  if (letters === 0) {
    return LANG_UNKNOWN;
  }
  if (stats.kana > 0) {
    return LANG_JA;
  }
  if (stats.hangul > 0 && stats.hangul * 2 >= letters) {
    return LANG_KO;
  }
  if (stats.cyrillic > 0 && stats.cyrillic * 2 >= letters) {
    return LANG_RU;
  }
  if (stats.han === 0) {
    return stats.latin > 0 ? LANG_EN : LANG_UNKNOWN;
  }
  if (stats.latin === 0) {
    return LANG_ZH;
  }
  return stats.han * 2 >= (stats.han + stats.latin) ? LANG_ZH : LANG_EN;
}

/**
 * 这段文本值不值得送去翻译。
 * 纯数字（"12"）、纯符号（"***"）、纯空白都返回 false —— 翻了只会得到垃圾，
 * 还要占一次请求配额。TranslateBatcher 用它把这些段落原样跳过。
 */
export function hasTranslatableText(text: string): boolean {
  return letterCount(analyzeText(text)) > 0;
}

/** 把任意 from 归一化成 gtx 认识的写法（上游 AUTO = 'auto'） */
export function normalizeFromLang(from: string): string {
  const v: string = from.trim().toLowerCase();
  if (v.length === 0 || v === LANG_AUTO || v === LANG_UNKNOWN) {
    return LANG_AUTO;
  }
  return v;
}

/** 归一出目标语言（空串按 auto 处理不了，回落到英文，避免请求 400） */
export function normalizeToLang(to: string): string {
  const v: string = to.trim().toLowerCase();
  return v.length === 0 || v === LANG_UNKNOWN ? LANG_EN : v;
}

/* ══════════════════════════ Google（免费 gtx） ══════════════════════════ */

/**
 * Google 翻译 Web 接口（免费，无需 key）。
 *
 * 请求：GET https://translate.googleapis.com/translate_a/single
 *          ?client=gtx&sl={from}&tl={to}&dj=1&dt=t&ie=UTF-8&q={encoded}
 * 响应（dj=1 时是 JSON）：{"sentences":[{"trans":"你好","orig":"Hello"},...],"src":"en"}
 * 解析口径与上游一致：把 sentences[].trans 依次拼接，空则视为失败。
 *
 * 已知限制（上游 GoogleTranslateClient 的注释里写得很清楚，这里保持一致）：
 * 它会**重写空白与标点**、不能保证按输入分行。所以 TranslateBatcher 一次只送一段，
 * 自己维护段落对齐——不要试图把多段拼成一次请求再靠换行拆回来。
 */
export class GoogleTranslateEngine implements TranslateEngine {
  name: string = TRANSLATE_ENGINE_GOOGLE;
  maxCharsPerRequest: number = GOOGLE_MAX_CHARS_PER_REQUEST;
  private endpoint: string;

  constructor(endpoint: string = GOOGLE_GTX_ENDPOINT) {
    this.endpoint = endpoint.length > 0 ? endpoint : GOOGLE_GTX_ENDPOINT;
  }

  async translate(text: string, from: string, to: string): Promise<string> {
    const body: string = text.trim();
    if (body.length === 0) {
      return '';
    }
    if (body.length > this.maxCharsPerRequest) {
      // 宁可直接报错，也不要让引擎悄悄截断：截断=丢内容，上层还以为翻完了
      throw new Error('Google 单次请求超限：' + body.length + ' > ' + this.maxCharsPerRequest
        + '（应由 TranslateBatcher 切块）');
    }
    const url: string = GoogleTranslateEngine.buildUrl(body, from, to, this.endpoint);
    const resp: StrResponse = await HttpClient.get(url);
    if (!resp.ok) {
      throw new Error('Google 翻译请求失败：HTTP ' + resp.code
        + (resp.error.length > 0 ? ' ' + resp.error : ''));
    }
    const translated: string = GoogleTranslateEngine.parseGtxResponse(resp.body);
    if (translated.length === 0) {
      throw new Error('Google 翻译返回空结果');
    }
    return translated;
  }

  /** 组请求 URL（纯函数；单独抽出来便于断言编码与参数） */
  static buildUrl(text: string, from: string, to: string, endpoint: string = GOOGLE_GTX_ENDPOINT): string {
    const base: string = endpoint.length > 0 ? endpoint : GOOGLE_GTX_ENDPOINT;
    const sl: string = normalizeFromLang(from);
    const tl: string = normalizeToLang(to);
    return base + '?client=gtx&sl=' + encodeURIComponent(sl) + '&tl=' + encodeURIComponent(tl)
      + '&dj=1&dt=t&ie=UTF-8&q=' + Codec.encodeUriComponent(text);
  }

  /**
   * 解析 gtx 响应体（纯函数）。
   * sentences 里可能混着不带 trans 的项（音标之类），跳过即可；全空返回空串。
   */
  static parseGtxResponse(body: string): string {
    const root: Record<string, ESObject> | null = JsonUtils.parseObject(body);
    if (root === null) {
      return '';
    }
    const sentences: ESObject[] = JsonUtils.getArray(root, 'sentences') ?? [];
    let out: string = '';
    for (let i = 0; i < sentences.length; i++) {
      const item: Record<string, ESObject> | null =
        JsonUtils.parseObject(JsonUtils.stringify(sentences[i]));
      if (item === null) {
        continue;
      }
      out += JsonUtils.getString(item, 'trans', '');
    }
    return out.trim();
  }

  /** 服务端识别出的源语言（响应里的 src），拿不到返回 '' */
  static parseGtxSource(body: string): string {
    const root: Record<string, ESObject> | null = JsonUtils.parseObject(body);
    if (root === null) {
      return '';
    }
    return JsonUtils.getString(root, 'src', '');
  }
}

/* ══════════════════════════ 彩云小译（可选） ══════════════════════════ */

/**
 * 彩云小译（可选引擎，需用户自备 token）。
 *
 * 请求：POST https://api.interpreter.caiyunai.com/v1/translator
 *   header: content-type: application/json / x-authorization: token {token}
 *   body  : {"source":["文本"],"trans_type":"en2zh","request_id":"...","detect":true}
 * 响应：{"target":["译文"],"confidence":[...],"detect":"en"}
 *
 * 与 Google 引擎的差别：它**支持一次提交多个 source**，但 TranslateEngine 接口是
 * 「一次一段」，所以这里只放一段（保持所有引擎可互换；批量优化留给将来单独的方法，
 * 不在接口里留半实现）。
 */
export class CaiyunTranslateEngine implements TranslateEngine {
  name: string = TRANSLATE_ENGINE_CAIYUN;
  maxCharsPerRequest: number = CAIYUN_MAX_CHARS_PER_REQUEST;
  private token: string;
  private endpoint: string;
  /** 请求序号（彩云的 request_id 只用于服务端去重，客户端给个递增值即可） */
  private seq: number = 0;

  constructor(token: string = '', endpoint: string = CAIYUN_ENDPOINT) {
    this.token = token.trim();
    this.endpoint = endpoint.length > 0 ? endpoint : CAIYUN_ENDPOINT;
  }

  /** token 是否已配置（配置页据此提示） */
  hasToken(): boolean {
    return this.token.length > 0;
  }

  async translate(text: string, from: string, to: string): Promise<string> {
    const body: string = text.trim();
    if (body.length === 0) {
      return '';
    }
    if (this.token.length === 0) {
      throw new Error('彩云小译未配置 token，请在设置里填写（或改用 Google 引擎）');
    }
    if (body.length > this.maxCharsPerRequest) {
      throw new Error('彩云小译单次请求超限：' + body.length + ' > ' + this.maxCharsPerRequest);
    }
    this.seq++;
    const payload: string = CaiyunTranslateEngine.buildPayload(body, from, to, this.seq);
    const headers: Map<string, string> = new Map<string, string>();
    headers.set('content-type', 'application/json');
    headers.set('x-authorization', 'token ' + this.token);
    const resp: StrResponse = await HttpClient.post(this.endpoint, payload, headers);
    if (!resp.ok) {
      throw new Error('彩云小译请求失败：HTTP ' + resp.code
        + (resp.error.length > 0 ? ' ' + resp.error : ''));
    }
    const translated: string = CaiyunTranslateEngine.parseResponse(resp.body);
    if (translated.length === 0) {
      throw new Error('彩云小译返回空结果');
    }
    return translated;
  }

  /** 组请求体（纯函数） */
  static buildPayload(text: string, from: string, to: string, seq: number): string {
    const source: string[] = [text];
    const transType: string = CaiyunTranslateEngine.transType(from, to);
    const payload: string = '{"source":' + JSON.stringify(source)
      + ',"trans_type":' + JSON.stringify(transType)
      + ',"request_id":"legado-harmony-' + seq + '"'
      + ',"detect":true}';
    return payload;
  }

  /**
   * from2to 写法：彩云只认 zh / en / ja 之间，其余一律 auto2{to}。
   * 自动识别时用 auto2{to}，让服务端自己判断（它的 detect 比本地粗判准）。
   */
  static transType(from: string, to: string): string {
    const f: string = normalizeFromLang(from);
    const t: string = normalizeToLang(to);
    const supported: string = 'zh,en,ja';
    if (f === LANG_AUTO || supported.indexOf(f) < 0 || supported.indexOf(t) < 0 || f === t) {
      return 'auto2' + t;
    }
    return f + '2' + t;
  }

  /** 解析响应体（纯函数）：target 数组拼成一段 */
  static parseResponse(body: string): string {
    const root: Record<string, ESObject> | null = JsonUtils.parseObject(body);
    if (root === null) {
      return '';
    }
    const target: ESObject[] = JsonUtils.getArray(root, 'target') ?? [];
    let out: string = '';
    for (let i = 0; i < target.length; i++) {
      const item: ESObject = target[i];
      if (typeof item === 'string') {
        out += item as string;
      }
    }
    return out.trim();
  }
}

/* ══════════════════════════ 引擎注册表 ══════════════════════════ */

/**
 * 引擎注册表：配置里存引擎名，运行期按名字取实例。
 * 不给单例——同一次阅读里可能要同时持有 Google 与彩云两个引擎（对比效果），
 * 单例会逼出「改全局再改回来」的脏写法。
 */
export class TranslateEngineRegistry {
  private engines: Map<string, TranslateEngine> = new Map<string, TranslateEngine>();
  /** 注册顺序（配置页按此顺序展示，不随 Map 排序变化） */
  private order: string[] = [];

  /** 注册（同名覆盖，不改变它在列表中的位置） */
  register(engine: TranslateEngine): TranslateEngineRegistry {
    // 与 get() 一致统一 lowercase：否则自定义大写名引擎 register 存 'MyEngine'、
    // get() 查 'myengine' 恒 miss、getOrDefault 永远回落第一个（P2）
    const name: string = engine.name.trim().toLowerCase();
    if (name.length === 0) {
      throw new Error('翻译引擎名不能为空');
    }
    if (!this.engines.has(name)) {
      this.order.push(name);
    }
    this.engines.set(name, engine);
    return this;
  }

  /** 按名字取；未注册返回 null（调用方给默认引擎，别让设置项写错就崩） */
  get(name: string): TranslateEngine | null {
    const engine: TranslateEngine | undefined = this.engines.get(name.trim().toLowerCase());
    return engine === undefined ? null : engine;
  }

  /** 取；未注册时回落到第一个已注册引擎（一个都没注册则抛错） */
  getOrDefault(name: string): TranslateEngine {
    const hit: TranslateEngine | null = this.get(name);
    if (hit !== null) {
      return hit;
    }
    for (let i = 0; i < this.order.length; i++) {
      const engine: TranslateEngine | undefined = this.engines.get(this.order[i]);
      if (engine !== undefined) {
        return engine;
      }
    }
    throw new Error('没有可用的翻译引擎');
  }

  /** 已注册引擎名（注册顺序） */
  names(): string[] {
    return this.order.slice(0);
  }

  size(): number {
    return this.order.length;
  }

  /** 默认注册表：Google 恒有；彩云有 token 才注册（没 token 的引擎只是噪音） */
  static createDefault(caiyunToken: string = ''): TranslateEngineRegistry {
    const registry: TranslateEngineRegistry = new TranslateEngineRegistry();
    registry.register(new GoogleTranslateEngine());
    if (caiyunToken.trim().length > 0) {
      registry.register(new CaiyunTranslateEngine(caiyunToken));
    }
    return registry;
  }
}

/* ══════════════════════════ 工具 ══════════════════════════ */

/** 错误对象 → 可读文本（catch 到的 e 在 ArkTS 里只能用 as 收窄，禁止 any） */
export function describeError(e: ESObject): string {
  if (e === null || e === undefined) {
    return '未知错误';
  }
  const err: Error = e as Error;
  const msg: string = err.message;
  if (msg !== undefined && msg !== null && msg.length > 0) {
    return msg;
  }
  const name: string = err.name;
  return name !== undefined && name !== null && name.length > 0 ? name : '未知错误';
}

/**
 * MyMemory 翻译引擎（免 key，国内可直连，作为默认引擎）。
 *
 * 与 Google 的差别：
 *   · 语言对是 `langpair=zh|en` 一个参数，不是分开的 sl/tl
 *   · 成功时要看 responseStatus，200 之外的错误信息在 responseDetails 里
 *   · 单次请求字符数很小（免费额度按字节算），超限必须由 TranslateBatcher 切块
 */
export class MyMemoryTranslateEngine implements TranslateEngine {
  name: string = TRANSLATE_ENGINE_MYMEMORY;
  maxCharsPerRequest: number = MYMEMORY_MAX_CHARS_PER_REQUEST;
  private endpoint: string;

  constructor(endpoint: string = MYMEMORY_ENDPOINT) {
    this.endpoint = endpoint.length > 0 ? endpoint : MYMEMORY_ENDPOINT;
  }

  async translate(text: string, from: string, to: string): Promise<string> {
    const body: string = text.trim();
    if (body.length === 0) {
      return '';
    }
    if (body.length > this.maxCharsPerRequest) {
      throw new Error('MyMemory 单次请求超限：' + body.length + ' > ' + this.maxCharsPerRequest
        + '（应由 TranslateBatcher 切块）');
    }
    const url: string = MyMemoryTranslateEngine.buildUrl(body, from, to, this.endpoint);
    const resp: StrResponse = await HttpClient.get(url);
    if (!resp.ok) {
      throw new Error('MyMemory 翻译请求失败：HTTP ' + resp.code
        + (resp.error.length > 0 ? ' ' + resp.error : ''));
    }
    const translated: string = MyMemoryTranslateEngine.parseResponse(resp.body);
    if (translated.length === 0) {
      throw new Error('MyMemory 翻译返回空结果');
    }
    return translated;
  }

  /** 组请求 URL（纯函数，便于断言编码） */
  static buildUrl(text: string, from: string, to: string, endpoint: string = MYMEMORY_ENDPOINT): string {
    const base: string = endpoint.length > 0 ? endpoint : MYMEMORY_ENDPOINT;
    const sl: string = normalizeFromLang(from);
    const tl: string = normalizeToLang(to);
    return base + '?q=' + encodeURIComponent(text)
      + '&langpair=' + encodeURIComponent(sl + '|' + tl);
  }

  /**
   * 解析响应。成功返回译文，失败返回空串（由调用方按「返回空结果」报错）。
   * responseStatus 非 200 时把 responseDetails 一起抛出来，便于定位配额/语言对问题。
   */
  static parseResponse(body: string): string {
    const root: Record<string, ESObject> | null = JsonUtils.parseObject(body);
    if (root === null) {
      return '';
    }
    const status: number = JsonUtils.getIntAt(root, 'responseStatus', 200);
    if (status !== 200) {
      const detail: string = JsonUtils.getStringAt(root, 'responseDetails', `${status}`);
      throw new Error('MyMemory 拒绝请求：' + detail);
    }
    return JsonUtils.getStringAt(root, 'responseData.translatedText', '').trim();
  }
}

/**
 * 有道翻译引擎（默认）。
 *
 * 语言码有一处坑：简体中文要写 `zh-CHS`，传 `zh` 会翻不出东西；
 * 其余 en/ja/ko/ru 与项目内部的代码一致。
 */
export class YoudaoTranslateEngine implements TranslateEngine {
  name: string = TRANSLATE_ENGINE_YOUDAO;
  maxCharsPerRequest: number = YOUDAO_MAX_CHARS_PER_REQUEST;
  private endpoint: string;
  /** 自定义接口的鉴权密钥（settings.translate.apiKey），仅本机保存 */
  private apiKey: string;

  constructor(endpoint: string = YOUDAO_ENDPOINT, apiKey: string = '') {
    this.endpoint = endpoint.length > 0 ? endpoint : YOUDAO_ENDPOINT;
    this.apiKey = apiKey === null || apiKey === undefined ? '' : apiKey;
  }

  async translate(text: string, from: string, to: string): Promise<string> {
    const body: string = text.trim();
    if (body.length === 0) {
      return '';
    }
    if (body.length > this.maxCharsPerRequest) {
      throw new Error('有道单次请求超限：' + body.length + ' > ' + this.maxCharsPerRequest
        + '（应由 TranslateBatcher 切块）');
    }
    let url: string = YoudaoTranslateEngine.buildUrl(body, from, to, this.endpoint);
    // 有 apiKey 时作为 key 参数附加（自建/鉴权型翻译服务用）
    if (this.apiKey.length > 0) {
      url += '&key=' + encodeURIComponent(this.apiKey);
    }
    const resp: StrResponse = await HttpClient.get(url);
    if (!resp.ok) {
      throw new Error('有道翻译请求失败：HTTP ' + resp.code
        + (resp.error.length > 0 ? ' ' + resp.error : ''));
    }
    const translated: string = YoudaoTranslateEngine.parseResponse(resp.body);
    if (translated.length === 0) {
      throw new Error('有道翻译返回空结果');
    }
    return translated;
  }

  /** 组请求 URL（纯函数，便于断言语言码映射） */
  static buildUrl(text: string, from: string, to: string, endpoint: string = YOUDAO_ENDPOINT): string {
    const base: string = endpoint.length > 0 ? endpoint : YOUDAO_ENDPOINT;
    return base + '?q=' + encodeURIComponent(text)
      + '&from=' + encodeURIComponent(YoudaoTranslateEngine.langCode(from))
      + '&to=' + encodeURIComponent(YoudaoTranslateEngine.langCode(to));
  }

  /** 项目内部语言码 → 有道语言码（zh 必须写成 zh-CHS） */
  static langCode(code: string): string {
    const c: string = code.trim().toLowerCase();
    if (c === 'zh' || c === 'zh-cn' || c === 'zh-chs' || c === 'chinese') {
      return 'zh-CHS';
    }
    if (c === 'zh-tw' || c === 'zh-cht') {
      return 'zh-CHT';
    }
    if (c.length === 0 || c === 'auto' || c === 'unknown') {
      // 有道没有 auto，给个保守默认
      return 'zh-CHS';
    }
    return c;
  }

  /** 解析响应：errorCode 非 0 抛错，成功把 translation 数组合并成一行一段 */
  static parseResponse(body: string): string {
    const root: Record<string, ESObject> | null = JsonUtils.parseObject(body);
    if (root === null) {
      return '';
    }
    const code: number = JsonUtils.getIntAt(root, 'errorCode', -1);
    if (code !== 0) {
      throw new Error('有道翻译返回错误码：' + code);
    }
    const list: ESObject[] = JsonUtils.getArray(root, 'translation') ?? [];
    const parts: string[] = [];
    for (let i = 0; i < list.length; i++) {
      const item: ESObject = list[i];
      if (typeof item === 'string') {
        parts.push(item as string);
      }
    }
    return parts.join('\n').trim();
  }
}
