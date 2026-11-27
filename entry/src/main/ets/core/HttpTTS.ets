/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/HttpTTS.kt（4001 字节）
 * 表：httpTTS（DDL 见 data/db/Schema.ets → SQL_CREATE_HTTP_TTS）
 *
 * 差异：
 *   · Kotlin data class HttpTTS : BaseSource + Parcelable + Room @Entity
 *     → 普通 class，无参构造 + 字段全默认值（relationalStore 反序列化需要）
 *   · **不** extends core/BaseSource.ets：httpTTS 是「朗读引擎源」，上游虽然有 sourceUrl/
 *     variableComment 等公共列，但朗读链路一个都不读；套上 BaseSource 会带进 20 多个恒空字段，
 *     导入导出的 JSON 也会多出无关键。公共列的语义（getKey/getTag）在本类里按需实现。
 *   · Room @PrimaryKey 默认 System.currentTimeMillis() → id: number 默认 0（= 未赋值），
 *     插入时由调用方赋当前毫秒；`httpTts:0` 只在「还没入库」时出现，入库后 id 唯一
 *   · Int? → number + 哨兵 HTTP_TTS_SPEED_UNSET(-1)（= Kotlin 的 null，按默认 5 处理）
 *   · Boolean? → boolean；String? → string（'' = 未设置）；Long → number（毫秒在安全整数范围内）
 *   · synthesisThreadCount 的 1..8 收窄放在 fromJson / clampSynthesisThreadCount 里
 *     （Kotlin 在 fromJsonDoc 里 coerceIn）
 *   · loginUi 上游可能是 JSON 数组（fromJsonDoc 里 `if (loginUi is List<*>) GSON.toJson`），
 *     这里同样：数组 → JSON 串，其余按字符串收
 *
 * ⚠ 字段映射（装配成 readaloud/TtsEngine.ets 的 HttpTtsProfile 时按这张表抄字段）：
 *     HttpTTS.url         → HttpTtsProfile.urlTemplate   ← 名字不同，最容易踩
 *     HttpTTS.name        → HttpTtsProfile.name
 *     HttpTTS.header      → HttpTtsProfile.headerText
 *     HttpTTS.contentType → HttpTtsProfile.contentType
 *     HttpTTS.speed       → HttpTtsProfile.sourceSpeed   ← 同口径（0..80，5 = 1 倍速）
 *     getKey()            → HttpTtsProfile.engineKey     ← `httpTts:<id>`，进缓存 key
 *   HttpTtsProfile 里剩下的 method / bodyTemplate / responseFormat / audioJsonField 上游没有，
 *   是本工程在 `{{speakText}}` 模板之外补的配置项，由设置页填写。
 *
 * 本文件零 import：core 是最底层，既不引其他实体也不引 readaloud/。
 */

/* ══════════════════════════ 常量 ══════════════════════════ */

/**
 * 源声明的合成并发上限的取值范围，对应 Kotlin HttpTTS.MAX_SYNTHESIS_THREAD_COUNT。
 * 与朗读设置里全局并发的取值范围一致：源只能比全局更保守，不能更激进。
 */
export const HTTP_TTS_MAX_SYNTHESIS_THREAD_COUNT: number = 8;
export const HTTP_TTS_MIN_SYNTHESIS_THREAD_COUNT: number = 1;

/** 源级语速口径 0..80，实际倍速 = (speed + 5) / 10（与 readaloud/TtsEngine 的 TTS_SOURCE_SPEED_* 一致） */
export const HTTP_TTS_SPEED_MIN: number = 0;
export const HTTP_TTS_SPEED_MAX: number = 80;

/** 默认源语速 5 → 1.0 倍速 */
export const HTTP_TTS_SPEED_DEFAULT: number = 5;

/** speed 的「未设置」哨兵，对应 Kotlin 的 `var speed: Int? = null`（未设置时按 HTTP_TTS_SPEED_DEFAULT） */
export const HTTP_TTS_SPEED_UNSET: number = -1;

/** 引擎标识前缀，对应 legado BaseSource.getKey() 的 `httpTts:$id` */
export const HTTP_TTS_KEY_PREFIX: string = 'httpTts:';

/* ══════════════════════════ JSON 读写工具 ══════════════════════════ */

/** 取字符串字段；缺失/类型不符 → def（对应 Kotlin readString） */
function readStr(o: Record<string, ESObject>, key: string, def: string): string {
  const v: ESObject = o[key];
  return typeof v === 'string' ? v as string : def;
}

/** 取数值字段；缺失/类型不符 → def（对应 Kotlin readInt / readLong） */
function readNum(o: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = o[key];
  return typeof v === 'number' ? v as number : def;
}

/** 取布尔字段；兼容 SQLite 的 0/1 与 "1"/"true"（对应 Kotlin readBool） */
function readBool(o: Record<string, ESObject>, key: string, def: boolean): boolean {
  const v: ESObject = o[key];
  if (typeof v === 'boolean') {
    return v as boolean;
  }
  if (typeof v === 'number') {
    return (v as number) !== 0;
  }
  if (typeof v === 'string') {
    const s: string = (v as string).trim().toLowerCase();
    return s === 'true' || s === '1';
  }
  return def;
}

/** 夹到 [min, max]（Kotlin 的 coerceIn） */
function clampInt(value: number, min: number, max: number): number {
  const v: number = Math.round(value);
  if (v < min) {
    return min;
  }
  if (v > max) {
    return max;
  }
  return v;
}

/* ══════════════════════════ 实体 ══════════════════════════ */

/**
 * 在线朗读引擎（httpTTS 源）：一条记录 = 一个「URL 模板 + header + 返回格式」的合成接口。
 *
 * 朗读链路的消费点在 readaloud/TtsEngine.ets 的 HttpTtsEngine：拼 url / 拼 body / 解响应。
 * 它只吃 HttpTtsProfile（纯数据），所以本实体的作用是「把用户配的源存下来」，
 * 装配处按文件头的映射表抄一次字段即可。
 */
export class HttpTTS {
  /** 主键（对应 Kotlin @PrimaryKey id，默认 System.currentTimeMillis()）；0 = 尚未入库 */
  id: number = 0;

  /** 引擎名，也是 getTag() 的返回值（列表展示 + 报错文案里的引擎名） */
  name: string = '';

  /**
   * 合成接口 url 模板，必须含 `{{speakText}}`（可含 `{{speakSpeed}}` / `{{speakVoice}}` /
   * `{{speakSpeedTimes}}`）。对应 Kotlin `var url: String`。
   * ⚠ 字段名与 readaloud 侧不同：装配成 HttpTtsProfile 时赋给 `urlTemplate`。
   */
  url: string = '';

  /** 源声明的返回类型（audio/mpeg、audio/wav…）；'' = 留空，按响应推断 */
  contentType: string = '';

  /** 并发率（上游 BaseSource 公共列，原样保留；本工程的合成并发看 synthesisThreadCount） */
  concurrentRate: string = '0';

  /** 登录 url（上游 BaseSource 公共列；朗读引擎多数用不到，保留以兼容源导入） */
  loginUrl: string = '';

  /** 登录 UI（JSON 串；上游可能给 JSON 数组，fromJson 会把数组原样转成 JSON 串） */
  loginUi: string = '';

  /** header 配置：JSON 对象或多行 `key: value`，两种写法 HttpTtsEngine 的 header 解析都认 */
  header: string = '';

  /** jsLib（上游 BaseSource 公共列，保留以兼容源导入；朗读链路不执行它） */
  jsLib: string = '';

  /** 是否启用 cookieJar（上游 Boolean?，默认 0/false） */
  enabledCookieJar: boolean = false;

  /** 登录校验 js（同 jsLib，保留字段不执行） */
  loginCheckJs: string = '';

  /**
   * 源级语速 0..80，实际倍速 = (speed + 5) / 10；HTTP_TTS_SPEED_UNSET(-1) = 上游 null，
   * 此时按 HTTP_TTS_SPEED_DEFAULT(5) 即 1 倍速。
   * 仅当源接口支持语速参数（`{{speakSpeed}}` / `{{speakSpeedTimes}}`）时才影响合成结果。
   */
  speed: number = HTTP_TTS_SPEED_UNSET;

  /**
   * 源自己声明的合成并发上限 1..8（见 HTTP_TTS_MAX_SYNTHESIS_THREAD_COUNT）。
   *
   * 外部源（含上游导出的 httpTTS.json）会带这个字段，导入时保留：实时、试听、预合成
   * 共用此源的配额；预合成另受全局任务上限约束，所以这里只会更保守。
   */
  synthesisThreadCount: number = HTTP_TTS_MIN_SYNTHESIS_THREAD_COUNT;

  /** 最后更新时间（毫秒）；0 = 未设置（Kotlin 默认 System.currentTimeMillis()） */
  lastUpdateTime: number = 0;

  /* ── 与上游 BaseSource 对齐的取标识方法 ── */

  /** 引擎名（legado BaseSource.getTag()） */
  getTag(): string {
    return this.name;
  }

  /**
   * 缓存 key 用的引擎标识（legado BaseSource.getKey() → `httpTts:$id`）。
   * 装配时直接赋给 HttpTtsProfile.engineKey：SpeechCache 的 key 里带它，
   * 换引擎必换 key，不会命中上一个引擎的音频。
   */
  getKey(): string {
    return `${HTTP_TTS_KEY_PREFIX}${this.id}`;
  }

  /** 源级语速（把哨兵换成默认值）：-1 → 5，其余夹到 0..80 */
  resolvedSpeed(): number {
    if (this.speed === HTTP_TTS_SPEED_UNSET || this.speed < HTTP_TTS_SPEED_MIN) {
      return HTTP_TTS_SPEED_DEFAULT;
    }
    if (this.speed > HTTP_TTS_SPEED_MAX) {
      return HTTP_TTS_SPEED_MAX;
    }
    return this.speed;
  }

  /** 合法化的合成并发上限（1..8），调用方拿它去建信号量 */
  resolvedSynthesisThreadCount(): number {
    return clampInt(this.synthesisThreadCount,
      HTTP_TTS_MIN_SYNTHESIS_THREAD_COUNT, HTTP_TTS_MAX_SYNTHESIS_THREAD_COUNT);
  }

  /** 是否配了 header（空串 / 只有空白的 '{ }' 视为没配） */
  hasHeader(): boolean {
    const text: string = this.header.trim();
    return text.length > 0 && text !== '{}';
  }

  /** 是否配了 url 模板（空模板的源不能参与朗读，HttpTtsEngine.prepareRequest 会抛错） */
  hasUrlTemplate(): boolean {
    return this.url.trim().length > 0;
  }

  /**
   * 从 JSON 还原（源导入 / 备份恢复）。
   * 脏 JSON 返回默认实例而不是抛错：一条坏源不该让整批导入失败。
   */
  static fromJson(text: string): HttpTTS {
    const r: HttpTTS = new HttpTTS();
    if (text.trim().length === 0) {
      return r;
    }
    try {
      const o = JSON.parse(text) as Record<string, ESObject>;
      if (o === null || o === undefined) {
        return r;
      }
      HttpTTS.fill(r, o);
    } catch (e) {
      return new HttpTTS();
    }
    return r;
  }

  /**
   * 从 JSON 数组还原（上游 fromJsonArray 的对应物）。
   * 与上游的差异：上游遇到坏元素 getOrThrow **整批失败**；这里逐条降级 ——
   * 非对象元素直接跳过，字段缺失/类型不符的元素退化成「字段为默认值」的实例。
   * 用户导入一个 200 条的源列表时，不该因为第 3 条少了 url 就全丢掉
   * （能不能用由调用方按 hasUrlTemplate() 筛）。
   */
  static fromJsonArray(text: string): HttpTTS[] {
    const out: HttpTTS[] = [];
    if (text.trim().length === 0) {
      return out;
    }
    try {
      const parsed: ESObject = JSON.parse(text) as ESObject;
      if (!Array.isArray(parsed)) {
        return out;
      }
      const items: ESObject[] = parsed as ESObject[];
      for (let i: number = 0; i < items.length; i++) {
        const item: ESObject = items[i];
        if (item === null || item === undefined || typeof item !== 'object') {
          continue;
        }
        out.push(HttpTTS.fromJson(JSON.stringify(item)));
      }
    } catch (e) {
      return out;
    }
    return out;
  }

  /** 逐字段填值（唯一一处「JSON 键 → 字段」的映射，fromJson 与 fromJsonArray 共用） */
  private static fill(r: HttpTTS, o: Record<string, ESObject>): void {
    r.id = readNum(o, 'id', r.id);
    r.name = readStr(o, 'name', r.name);
    r.url = readStr(o, 'url', r.url);
    r.contentType = readStr(o, 'contentType', r.contentType);
    r.concurrentRate = readStr(o, 'concurrentRate', r.concurrentRate);
    r.loginUrl = readStr(o, 'loginUrl', r.loginUrl);
    r.loginUi = HttpTTS.readLoginUi(o);
    r.header = readStr(o, 'header', r.header);
    r.jsLib = readStr(o, 'jsLib', r.jsLib);
    r.enabledCookieJar = readBool(o, 'enabledCookieJar', r.enabledCookieJar);
    r.loginCheckJs = readStr(o, 'loginCheckJs', r.loginCheckJs);
    const speed: number = readNum(o, 'speed', HTTP_TTS_SPEED_UNSET);
    r.speed = speed === HTTP_TTS_SPEED_UNSET ? HTTP_TTS_SPEED_UNSET
      : clampInt(speed, HTTP_TTS_SPEED_MIN, HTTP_TTS_SPEED_MAX);
    r.synthesisThreadCount = clampInt(readNum(o, 'synthesisThreadCount', r.synthesisThreadCount),
      HTTP_TTS_MIN_SYNTHESIS_THREAD_COUNT, HTTP_TTS_MAX_SYNTHESIS_THREAD_COUNT);
    r.lastUpdateTime = readNum(o, 'lastUpdateTime', r.lastUpdateTime);
  }

  /** loginUi 可能是字符串，也可能是 JSON 数组（上游 `if (loginUi is List<*>) GSON.toJson`） */
  private static readLoginUi(o: Record<string, ESObject>): string {
    const v: ESObject = o['loginUi'];
    if (typeof v === 'string') {
      return v as string;
    }
    if (v !== null && v !== undefined && Array.isArray(v)) {
      return JSON.stringify(v);
    }
    return '';
  }

  /** 序列化（键顺序 = 字段声明顺序；全部是原始值，直接 stringify 即合法 JSON） */
  toJson(): string {
    return JSON.stringify(this);
  }
}
