/**
 * 迁移自 legado（只做 J1 最小闭环范围）：
 *   app/src/main/java/io/legado/app/help/JsExtensions.kt
 *     base64Encode / base64Decode / encodeURI / strToBytes / bytesToStr /
 *     timeFormat / timeFormatUTC / log / logType / toast / longToast /
 *     randomUUID / toURL / toNumChapter
 *   app/src/main/java/io/legado/app/utils/HtmlFormatter.kt
 *     formatKeepImg                                       → htmlFormat
 *   app/src/main/java/io/legado/app/utils/MD5Utils.kt（旧版 JsExtensions 直接把它暴露成 java.md5Encode）
 *     md5Encode / md5Encode16
 *   app/src/main/java/io/legado/app/utils/JsURL.kt
 *     JsURL(url, baseUrl)                                 → toURL（只给绝对地址字符串，见差异⑦）
 *
 * 落地机制：ArkWeb 的**同步** JavaScriptProxy。
 *   WebviewController.registerJavaScriptProxy(jsObject, name, methodList, asyncMethodList?, permission?)
 *   · methodList      —— 同步方法，**可以返回值**：JS 里 `var s = java.md5Encode('a')` 立刻拿到结果
 *   · asyncMethodList —— 异步方法，声明注释明确写了不能取返回值
 *   书源 JS 全是同步语义（`var html = java.ajax(url)`），所以本类的方法**全部**注册进
 *   methodList，名字集中在 SYNC_METHOD_NAMES，供 JsEngine.registerBridge() 直接使用。
 *   （J1 不含 HTTP：ajax/get/post 等属 J2，见 docs/P2.6-js-engine-design.md §5.1/§6）
 *
 * 与 Kotlin 侧的差异（都是平台能力换实现，不是功能省略）：
 *   ① ArkTS 不支持方法重载：legado 的 (str) / (str, charset)、(url) / (url, baseUrl)
 *      这类重载合并成「必选参数 + 可选参数」一个签名。ArkWeb 不校验实参个数，
 *      JS 传 1 个或 2 个都能调进来，缺的参数按 undefined 处理。
 *   ② 参数容错：JS 传过来的可能是 string / number / boolean / null / undefined / 数组，
 *      一律先过 textOf() / toNumber() / numberList() 再进业务逻辑。书源作者写
 *      `java.timeFormat(1700000000000)` 和 `java.timeFormat('1700000000000')` 都能用——见 ⑤。
 *   ③ 异常不外抛：每个方法体都包 try/catch，失败返回 '' / [] / false 并把错误打到 console。
 *      同步 proxy 跑在 ETS 主线程上，抛出去会连累整个页面和后续所有桥接调用。
 *   ④ strToBytes 返回 number[] 而不是 ByteArray：ArkWeb 对参数/返回值的支持范围是
 *      string / number / boolean / 字典 / 数组（最多 10 层嵌套、每层 1 万条），
 *      Uint8Array 过不去。number[] 在 JS 侧仍然是 bytes[i] / bytes.length 的写法，
 *      只是没有 subarray 之类的 TypedArray 方法。
 *   ⑤ 字符集参数按 utils/Codec.normalizeCharsetName 归一化（"GB2312"/"gb_2312-80"/"utf8" 都认），
 *      认不出的退回 UTF-8 —— 与 Codec 的既有约定一致，不在这里抛异常。
 *   ⑥ encodeURI 按 java.net.URLEncoder.encode 的语义实现（application/x-www-form-urlencoded：
 *      空格 → '+'，保留集是 a-zA-Z0-9 和 .-*_），**不是** JS 的 encodeURI。
 *      legado 的 java.encodeURI 就是这个语义，照抄；需要 JS 语义请直接用 JS 侧的 encodeURI()。
 *   ⑦ toURL 返回**字符串**（等价 legado 的 JsURL.toString()），不返回 JsURL 对象：
 *      桥接层回传自定义对象的形状在 ArkWeb 上不可控。书源里最常见的
 *      `java.toURL(url, base).toString()` 因为字符串的 toString() 返回自身而照样能用；
 *      .host / .pathname / .searchParams 这些属性 J1 不提供（需要时 J3 用字典返回补）。
 *   ⑧ logType 把类型名**返回**给 JS（legado 返回 Unit/void）。纯增益，
 *      `java.logType(x)` 当语句用的写法不受影响。
 *   ⑨ toast / longToast 需要一个 UI 落点：桥接层被后台书源任务调用时没有 UIContext，
 *      所以这里只负责「入队 + 交给 JsToastSink」。UI 层启动时 bindToastSink()（示例见
 *      rule/js/jsrt.ets）；没绑定时消息留在队列（上限 32 条）并打 console.warn，不静默丢弃。
 *      另一个差异：legado 会拼上「书源 tag: 消息」，这里没有 source 概念（J1 不解析书源），
 *      只弹原文；等 analyze 层（J3）带来书源上下文后由调用方自己拼。
 *   ⑩ timeFormat 多了可选 pattern 参数（legado 固定 yyyy/MM/dd HH:mm，值取自 AppConst.dateFormat）；
 *      不传时行为与 legado 完全一致。
 *   ⑪ toNumChapter 的标题数字正则取自 AppPattern.titleNumPattern = (第)(.+?)(章)，
 *      数字解析复用 utils/StringUtils.stringToInt（全角转半角 + 中文数字）。
 */
import { util, url } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { Codec } from '../../utils/Codec';
import { DateUtils } from '../../utils/DateUtils';
import { StringUtils } from '../../utils/StringUtils';

/**
 * 注册到 registerJavaScriptProxy 同步 methodList 的方法名。
 * 顺序与下方 JavaBridge 的方法声明顺序一致；新增方法必须同时改这里，否则 JS 侧看不到。
 */
export const SYNC_METHOD_NAMES: string[] = [
  // 编解码（6）
  'base64Encode',
  'base64Decode',
  'encodeURI',
  'htmlFormat',
  'strToBytes',
  'bytesToStr',
  // 摘要（2）
  'md5Encode',
  'md5Encode16',
  // 日期（2）
  'timeFormat',
  'timeFormatUTC',
  // 其它（7）
  'log',
  'logType',
  'toast',
  'longToast',
  'randomUUID',
  'toURL',
  'toNumChapter',
];

/** 日志前缀 */
const LOG_TAG: string = '[JavaBridge]';

/** AppConst.dateFormat —— legado java.timeFormat(time) 的默认格式 */
const DEFAULT_TIME_PATTERN: string = 'yyyy/MM/dd HH:mm';

/** AppPattern.titleNumPattern */
const TITLE_NUM_PATTERN: RegExp = /(第)(.+?)(章)/;

/** java.net.URLEncoder 的保留集（字母数字 + . - * _），空格单独处理成 '+' */
const FORM_SAFE_CHARS: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-*_';

/** 队列里最多留多少条待弹的 toast */
const MAX_PENDING_TOASTS: number = 32;

/** 段落缩进（HtmlFormatter.PARAGRAPH_INDENT） */
const PARAGRAPH_INDENT: string = '　　';

// ─────────────────────── HtmlFormatter 用到的正则（原样移植） ───────────────────────
const HTML_NBSP: RegExp = /(&nbsp;)+/g;
const HTML_ESP: RegExp = /(&ensp;|&emsp;)/g;
const HTML_NO_PRINT: RegExp = /(&thinsp;|&zwnj;|&zwj;|\u2009|\u200C|\u200D)/g;
const HTML_WRAP: RegExp = /<\/?(?:div|p|br|hr|h\d|article|dd|dl)[^>]*>/g;
const HTML_COMMENT: RegExp = /<!--[^>]*-->/g;
/** (?!img) 负向前瞻：除 img 以外的标签全删 */
const HTML_NOT_IMG: RegExp = /<\/?(?!img)[a-zA-Z]+(?=[ >])[^<>]*>/g;
const HTML_INDENT_1: RegExp = /\s*\n+\s*/g;
const HTML_INDENT_2: RegExp = /^[\n\s]+/;
const HTML_LAST_SPACE: RegExp = /[\n\s]+$/;
const HTML_IMG_TAG: RegExp = /<img[^>]*>/gi;
/** 懒加载地址：data-src（分组 1 = 地址） */
const HTML_IMG_DATA_SRC: RegExp = /\sdata-src\s*=\s*['"]([^'">]+)['"]/i;
/** 普通地址：src（分组 1 = 地址） */
const HTML_IMG_SRC: RegExp = /\ssrc\s*=\s*['"]([^'">]+)['"]/i;

/**
 * toast 落点。桥接层不认识 ArkUI，只认这个接口：
 * UI 层用 UIContext.getPromptAction().showToast() 实现并 bindToastSink()（见 rule/js/jsrt.ets）。
 */
export interface JsToastSink {
  /** long=true 表示 legado 的 longToast（停留更久） */
  show(message: string, long: boolean): void;
}

/**
 * 书源 JS 里 `java.xxx(...)` 的宿主对象。
 * 全部为**实例方法**（proxy 注册的是对象实例，静态方法取不到），
 * 方法名必须与 SYNC_METHOD_NAMES 一一对应。
 */
export class JavaBridge {
  // ────────────────────────── toast 落点 ──────────────────────────

  private static toastSink: JsToastSink | null = null;
  private static pendingToasts: string[] = [];

  /** UI 层绑定 toast 落点；绑定后会把之前排队没弹的消息补弹出去 */
  static bindToastSink(sink: JsToastSink | null): void {
    JavaBridge.toastSink = sink;
    if (sink === null) {
      return;
    }
    const pending: string[] = JavaBridge.pendingToasts;
    JavaBridge.pendingToasts = [];
    for (let i = 0; i < pending.length; i++) {
      try {
        sink.show(pending[i], false);
      } catch (e) {
        console.warn(`${LOG_TAG} 补弹 toast 失败: ${JavaBridge.describe(e)}`);
      }
    }
  }

  /** 取出并清空还没弹出去的 toast（没有 sink 时由调用方自行展示） */
  static drainPendingToasts(): string[] {
    const pending: string[] = JavaBridge.pendingToasts;
    JavaBridge.pendingToasts = [];
    return pending;
  }

  // ────────────────────────── 编解码（5.3） ──────────────────────────

  /** base64 编码（UTF-8，无换行）；入参 null/undefined → '' */
  base64Encode(str: ESObject): string {
    try {
      return Codec.base64Encode(JavaBridge.textOf(str));
    } catch (e) {
      return JavaBridge.failText('base64Encode', e);
    }
  }

  /** base64 解码为字符串（UTF-8）；空白被剔除、URL-safe 变体自动兼容，非法输入返回 '' */
  base64Decode(str: ESObject): string {
    try {
      return Codec.base64Decode(JavaBridge.textOf(str));
    } catch (e) {
      return JavaBridge.failText('base64Decode', e);
    }
  }

  /**
   * java.net.URLEncoder.encode(str, "UTF-8") 的等价实现：
   * `java.net.URLEncoder.encode(str, charset)` 的移植。
   * 保留 a-zA-Z0-9 和 .-*_，空格 → '+'，其余按 **charset** 逐字节 %XX（大写）。
   * 注意这不是 JS 的 encodeURI（差异⑥）。
   *
   * legado 的签名是 `encodeURI(str: String, charset: String? = null)`，
   * 真实书源会写 `{{java.encodeURI(key, "gbk")}}` 去搜 GBK 站点
   * （笔趣阁 / 晋江 / 九猫 三个真实源），所以**第二个参数必须生效**：
   * 先按 charset 编成字节，再逐字节 %XX。只按 UTF-8 编会让这些站点的搜索直接失效。
   */
  encodeURI(str: ESObject, charset?: ESObject): string {
    try {
      const text: string = JavaBridge.textOf(str);
      if (text.length === 0) {
        return '';
      }
      const cs: string = charset === undefined || charset === null
        ? '' : JavaBridge.textOf(charset).trim();
      if (cs.length > 0 && Codec.normalizeCharsetName(cs) !== 'UTF-8') {
        return Codec.percentEncodeAsciiSafe(Codec.encodeBytes(text, cs), FORM_SAFE_CHARS, true);
      }
      const percent: string = Codec.percentEncode(text, FORM_SAFE_CHARS);
      return percent.replace(/%20/g, '+');
    } catch (e) {
      return JavaBridge.failText('encodeURI', e);
    }
  }

  /**
   * HtmlFormatter.formatKeepImg 的移植：HTML → 纯文本，但保留 <img>。
   * 段落分隔变 \n + 两个全角空格缩进，首尾空白清掉，
   * img 统一规范化成 <img src="...">（优先 data-src，其次 src）。
   */
  htmlFormat(str: ESObject): string {
    try {
      const html: string = JavaBridge.textOf(str);
      if (html.length === 0) {
        return '';
      }
      return JavaBridge.formatKeepImg(html);
    } catch (e) {
      return JavaBridge.failText('htmlFormat', e);
    }
  }

  /** 字符串 → 字节数组（number[]，见差异④）；charset 缺省 UTF-8 */
  strToBytes(str: ESObject, charset?: ESObject): number[] {
    try {
      const text: string = JavaBridge.textOf(str);
      if (text.length === 0) {
        return [];
      }
      const bytes: Uint8Array = Codec.encodeBytes(text, JavaBridge.textOf(charset));
      const out: number[] = [];
      for (let i = 0; i < bytes.length; i++) {
        out.push(bytes[i] & 0xFF);
      }
      return out;
    } catch (e) {
      JavaBridge.failText('strToBytes', e);
      return [];
    }
  }

  /**
   * 字节数组 → 字符串；charset 缺省 UTF-8。
   * 入参接受 number[]（java.strToBytes 的返回值）、hex 串、或 "104,105" 这种逗号串。
   */
  bytesToStr(bytes: ESObject, charset?: ESObject): string {
    try {
      const values: number[] = JavaBridge.numberList(bytes);
      if (values.length === 0) {
        return '';
      }
      const buf: Uint8Array = new Uint8Array(values.length);
      for (let i = 0; i < values.length; i++) {
        buf[i] = values[i] & 0xFF;
      }
      return Codec.decodeBytes(buf, JavaBridge.textOf(charset));
    } catch (e) {
      return JavaBridge.failText('bytesToStr', e);
    }
  }

  // ────────────────────────── 摘要（5.4 的 MD 部分） ──────────────────────────

  /** MD5，32 位小写 hex（与 MD5Utils.md5Encode 一致） */
  md5Encode(str: ESObject): string {
    try {
      return Codec.md5(JavaBridge.textOf(str));
    } catch (e) {
      return JavaBridge.failText('md5Encode', e);
    }
  }

  /** MD5 前 16 位 = 完整 hex 的 [8,24)（与 MD5Utils.md5Encode16 一致） */
  md5Encode16(str: ESObject): string {
    try {
      return Codec.md5_16(JavaBridge.textOf(str));
    } catch (e) {
      return JavaBridge.failText('md5Encode16', e);
    }
  }

  // ────────────────────────── 日期（5.5） ──────────────────────────

  /**
   * 毫秒时间戳格式化，默认 yyyy/MM/dd HH:mm（AppConst.dateFormat）。
   * 第二个参数是本项目新增的可选 pattern（差异⑩）；时间戳非法返回 ''。
   */
  timeFormat(time: ESObject, pattern?: ESObject): string {
    try {
      const millis: number = JavaBridge.toNumber(time, 0);
      if (millis <= 0) {
        return '';
      }
      const fmt: string = JavaBridge.textOf(pattern);
      return DateUtils.formatDate(millis, fmt.length > 0 ? fmt : DEFAULT_TIME_PATTERN);
    } catch (e) {
      return JavaBridge.failText('timeFormat', e);
    }
  }

  /**
   * 按固定时区偏移格式化，对应 SimpleTimeZone(sh, "UTC")：sh 是**小时偏移**（东八区传 8）。
   * 实现方式：把 UTC 时刻平移到目标时区后取 UTC 字段，再用同样的年月日时分秒造一个本地 Date，
   * 这样能直接复用 DateUtils.format 的 token 表（日期字符串本身与时区无关）。
   * 已知差异：目标时区那一刻正好落在本地夏令时跳变的空档里时，本地 Date 会顺延 1 小时
   * （中国无夏令时，书源日期用不到；如遇到请显式传 pattern 里的时区说明）。
   */
  timeFormatUTC(time: ESObject, format: ESObject, sh: ESObject): string {
    try {
      const millis: number = JavaBridge.toNumber(time, 0);
      if (millis <= 0) {
        return '';
      }
      const pattern: string = JavaBridge.textOf(format);
      const offsetHours: number = JavaBridge.toNumber(sh, 0);
      const shifted: number = millis + Math.round(offsetHours * 3600000);
      const utc: Date = new Date(shifted);
      const wall: Date = new Date(utc.getUTCFullYear(), utc.getUTCMonth(), utc.getUTCDate(),
        utc.getUTCHours(), utc.getUTCMinutes(), utc.getUTCSeconds(), utc.getUTCMilliseconds());
      return DateUtils.format(wall, pattern.length > 0 ? pattern : DEFAULT_TIME_PATTERN);
    } catch (e) {
      return JavaBridge.failText('timeFormatUTC', e);
    }
  }

  // ────────────────────────── 其它（5.8 的 J1 子集） ──────────────────────────

  /** 调试日志；返回值的字符串形式（legado 返回原值，差异见⑧，都是为了让链式写法可用） */
  log(msg: ESObject): string {
    try {
      const text: string = JavaBridge.textOf(msg);
      console.info(`${LOG_TAG} ${text}`);
      return text;
    } catch (e) {
      return JavaBridge.failText('log', e);
    }
  }

  /** 打印并返回类型描述（undefined / null / string / number / boolean / Array / object / function） */
  logType(value: ESObject): string {
    try {
      const name: string = JavaBridge.typeName(value);
      console.info(`${LOG_TAG} logType: ${name}`);
      return name;
    } catch (e) {
      return JavaBridge.failText('logType', e);
    }
  }

  /** 短 toast；没有绑定 JsToastSink 时入队（差异⑨） */
  toast(msg: ESObject): void {
    JavaBridge.enqueueToast(JavaBridge.textOf(msg), false);
  }

  /** 长 toast（停留时间更长，时长由 sink 决定） */
  longToast(msg: ESObject): void {
    JavaBridge.enqueueToast(JavaBridge.textOf(msg), true);
  }

  /** UUID v4（带连字符） */
  randomUUID(): string {
    try {
      return util.generateRandomUUID(true);
    } catch (e) {
      return JavaBridge.failText('randomUUID', e);
    }
  }

  /**
   * 相对地址 → 绝对地址（JsURL(url, baseUrl).toString()）。
   * base 为空时按绝对地址解析；解析失败原样返回入参（不抛，差异⑦）。
   */
  toURL(urlText: ESObject, baseUrl?: ESObject): string {
    const raw: string = JavaBridge.textOf(urlText);
    try {
      if (raw.length === 0) {
        return '';
      }
      const base: string = JavaBridge.textOf(baseUrl);
      const resolved: url.URL = base.length > 0 ? new url.URL(raw, base) : new url.URL(raw);
      return resolved.toString();
    } catch (e) {
      JavaBridge.consoleWarn('toURL', e);
      return raw;
    }
  }

  /**
   * 章节名里的数字归一化（AppPattern.titleNumPattern + StringUtils.stringToInt）：
   * 「第一百二十三章」→「第123章」。匹配不到 (第)(.+?)(章) 时原样返回。
   */
  toNumChapter(s: ESObject): string {
    try {
      const text: string = JavaBridge.textOf(s);
      if (text.length === 0) {
        return '';
      }
      const matched: RegExpExecArray | null = TITLE_NUM_PATTERN.exec(text);
      if (matched === null) {
        return text;
      }
      const num: number = StringUtils.stringToInt(matched[2]);
      return matched[1] + num.toString() + matched[3];
    } catch (e) {
      return JavaBridge.failText('toNumChapter', e);
    }
  }

  // ────────────────────────── 参数归一化 ──────────────────────────

  /**
   * 任意 JS 值 → 字符串。
   * undefined / null → ''；number 非有限值 → ''；数组/字典尽量给 JSON。
   */
  private static textOf(value: ESObject): string {
    if (value === undefined || value === null) {
      return '';
    }
    if (typeof value === 'string') {
      return value as string;
    }
    if (typeof value === 'number') {
      const n: number = value as number;
      return Number.isFinite(n) ? n.toString() : '';
    }
    if (typeof value === 'boolean') {
      return (value as boolean) ? 'true' : 'false';
    }
    try {
      const json: ESObject = JSON.stringify(value) as ESObject;
      if (typeof json === 'string') {
        return json as string;
      }
    } catch (e) {
      // 循环引用 / 不可序列化：退回 toString
    }
    return `${value as string}`;
  }

  /** 任意 JS 值 → 数字；非数字（含 undefined/null/NaN）返回 def */
  private static toNumber(value: ESObject, def: number): number {
    if (value === undefined || value === null) {
      return def;
    }
    if (typeof value === 'number') {
      const n: number = value as number;
      return Number.isFinite(n) ? n : def;
    }
    if (typeof value === 'boolean') {
      return (value as boolean) ? 1 : 0;
    }
    if (typeof value === 'string') {
      const n: number = Number.parseInt(value as string, 10);
      return Number.isNaN(n) ? def : n;
    }
    return def;
  }

  /** 任意 JS 值 → 字节数组；接受 number[]、hex 串、"1,2,3" 逗号串 */
  private static numberList(value: ESObject): number[] {
    const out: number[] = [];
    if (value === undefined || value === null) {
      return out;
    }
    if (Array.isArray(value)) {
      const items: ESObject[] = value as ESObject[];
      for (let i = 0; i < items.length; i++) {
        const item: ESObject = items[i];
        if (typeof item === 'number') {
          out.push((item as number) & 0xFF);
        } else {
          out.push(JavaBridge.toNumber(item, 0) & 0xFF);
        }
      }
      return out;
    }
    const text: string = JavaBridge.textOf(value).trim();
    if (text.length === 0) {
      return out;
    }
    if (text.indexOf(',') >= 0) {
      const parts: string[] = text.split(',');
      for (let i = 0; i < parts.length; i++) {
        if (parts[i].length > 0) {
          out.push(JavaBridge.toNumber(parts[i], 0) & 0xFF);
        }
      }
      return out;
    }
    if (Codec.isHex(text)) {
      const hexBytes: Uint8Array = Codec.fromHex(text);
      for (let i = 0; i < hexBytes.length; i++) {
        out.push(hexBytes[i] & 0xFF);
      }
    }
    return out;
  }

  /** JS 值 → 类型描述串（logType 用） */
  private static typeName(value: ESObject): string {
    if (value === undefined) {
      return 'undefined';
    }
    if (value === null) {
      return 'null';
    }
    if (Array.isArray(value)) {
      return 'Array';
    }
    return typeof value;
  }

  // ────────────────────────── 内部：HtmlFormatter ──────────────────────────

  /**
   * HtmlFormatter.formatKeepImg 的移植（redirectUrl 恒为 null，所以 img 的相对地址不补全，
   * 与 legado 的 java.htmlFormat(html) 行为一致）。
   */
  private static formatKeepImg(html: string): string {
    let out: string = html;
    out = out.replace(HTML_NBSP, ' ');
    out = out.replace(HTML_ESP, ' ');
    out = out.replace(HTML_NO_PRINT, '');
    out = out.replace(HTML_WRAP, '\n');
    out = out.replace(HTML_COMMENT, '');
    out = out.replace(HTML_NOT_IMG, '');
    out = out.replace(HTML_INDENT_1, '\n' + PARAGRAPH_INDENT);
    out = out.replace(HTML_INDENT_2, PARAGRAPH_INDENT);
    out = out.replace(HTML_LAST_SPACE, '');
    return JavaBridge.normalizeImgTags(out);
  }

  /** 把所有 img 标签规范化成 <img src="...">，src 优先取 data-src */
  private static normalizeImgTags(html: string): string {
    if (html.toLowerCase().indexOf('<img') < 0) {
      return html;
    }
    // 模块级 /g 正则的 lastIndex 会被上一次扫描留在中间位置（上次若中途抛异常更明显），
    // 每次进来先归零，避免第二次调用从字符串中间开始匹配
    HTML_IMG_TAG.lastIndex = 0;
    let out: string = '';
    let pos: number = 0;
    let matched: RegExpExecArray | null = HTML_IMG_TAG.exec(html);
    while (matched !== null) {
      out += html.substring(pos, matched.index);
      const raw: string = matched[0];
      const src: string = JavaBridge.imgSrcOf(raw);
      out += src.length === 0 ? '<img>' : `<img src="${src}">`;
      pos = matched.index + raw.length;
      matched = HTML_IMG_TAG.exec(html);
    }
    return out + html.substring(pos);
  }

  /** 在 img 标签里取地址：优先 data-src（懒加载），其次 src；都没有返回 '' */
  private static imgSrcOf(tag: string): string {
    const dataMatched: RegExpExecArray | null = HTML_IMG_DATA_SRC.exec(tag);
    if (dataMatched !== null) {
      return dataMatched[1];
    }
    const srcMatched: RegExpExecArray | null = HTML_IMG_SRC.exec(tag);
    if (srcMatched !== null) {
      return srcMatched[1];
    }
    return '';
  }

  // ────────────────────────── 内部：toast ──────────────────────────

  private static enqueueToast(message: string, long: boolean): void {
    try {
      const text: string = message.length === 0 ? '(空消息)' : message;
      const sink: JsToastSink | null = JavaBridge.toastSink;
      if (sink !== null) {
        sink.show(text, long);
        return;
      }
      if (JavaBridge.pendingToasts.length >= MAX_PENDING_TOASTS) {
        JavaBridge.pendingToasts.shift();
      }
      JavaBridge.pendingToasts.push(text);
      console.warn(`${LOG_TAG} toast 无落点，已入队（共 ${JavaBridge.pendingToasts.length} 条）: ${text}`);
    } catch (e) {
      console.warn(`${LOG_TAG} toast 失败: ${JavaBridge.describe(e)}`);
    }
  }

  // ────────────────────────── 内部：错误处理 ──────────────────────────

  /** 统一的失败出口：打日志 + 返回 ''（差异③） */
  private static failText(method: string, e: ESObject): string {
    JavaBridge.consoleWarn(method, e);
    return '';
  }

  private static consoleWarn(method: string, e: ESObject): void {
    console.warn(`${LOG_TAG} ${method} 失败: ${JavaBridge.describe(e)}`);
  }

  /** 异常 → 可读串；兼容 BusinessError / Error / 纯字符串 */
  private static describe(e: ESObject): string {
    if (e === undefined) {
      return 'undefined';
    }
    if (e === null) {
      return 'null';
    }
    if (typeof e === 'string') {
      return e as string;
    }
    const err: BusinessError = e as BusinessError;
    if (typeof err.message === 'string' && err.message.length > 0) {
      const code: string = typeof err.code === 'number' ? `code=${err.code} ` : '';
      return code + err.message;
    }
    return `${e as string}`;
  }
}
