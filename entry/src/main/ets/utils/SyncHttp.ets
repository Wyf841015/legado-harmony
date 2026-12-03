/**
 * 同步 HTTP 的 ArkTS 门面。
 *
 * 底层是 entry/src/main/cpp 里的 N-API 实现（libentry.so）：
 *   · 能 dlopen 到系统 libcurl → 走 curl_easy，HTTPS 原生支持
 *   · 否则 → raw socket 手写 HTTP/1.1（只支持 http://）
 *
 * 为什么必须同步：@js 段夹在复合规则中间（`@css:.a@text@js:result.replace(...)`），
 * 解释器是同步求值的。ArkTS 的 @ohos.net.http 只有 Promise 形态，没法在同步
 * 调用链上等结果 —— 所以这一层下沉到 native 真阻塞。
 *
 * 书源 JS 里的 java.ajax(url) / java.post(url, body) / java.connect(url) 都走这里。
 */
import entry from 'libentry.so';
import { SettingsBridge, KEY_STRIP_REFERER, KEY_BLOCK_PRIVATE_NET } from './SettingsBridge';
import { Codec } from './Codec';

/** 请求选项（字段名与 napi_init.cpp 里读取的键一一对应） */
export interface SyncHttpOptions {
  url: string;
  method?: string;
  body?: string;
  userAgent?: string;
  cookie?: string;
  referer?: string;
  headers?: string[];
  timeoutMs?: number;
}

/**
 * 传给 native 的载荷。字段名必须与 napi_init.cpp 里 GetStrProp/GetIntProp/GetStrArrayProp
 * 读取的键一致（url / method / body / userAgent / cookie / referer / headers / timeoutMs）。
 */
interface SyncHttpPayload {
  url: string;
  method: string;
  body: string;
  userAgent: string;
  cookie: string;
  referer: string;
  headers: string[];
  timeoutMs: number;
}

/** 同步请求的结果 */
export class SyncHttpResult {
  ok: boolean = false;
  text: string = '';
  /** 失败原因（ok=false 时有值） */
  error: string = '';

  static success(text: string): SyncHttpResult {
    const r: SyncHttpResult = new SyncHttpResult();
    r.ok = true;
    r.text = text;
    return r;
  }

  static failure(error: string): SyncHttpResult {
    const r: SyncHttpResult = new SyncHttpResult();
    r.ok = false;
    r.error = error;
    return r;
  }
}

/** 默认 UA：与内置 HttpClient 保持一致，避免部分站点按 UA 拒请求 */
/** 私网地址字面量判定，与 HttpClient.validateUrl 口径一致 */
function isPrivateUrl(url: string): boolean {
  const lower: string = url.toLowerCase();
  if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
    return true;
  }
  let host: string = lower.substring(lower.indexOf('://') + 3);
  const cut: number = host.search(/[/\?#]/);
  host = cut >= 0 ? host.substring(0, cut) : host;
  const at: number = host.indexOf('@');
  if (at >= 0) {
    host = host.substring(at + 1);
  }
  if (host.startsWith('[')) {
    const end: number = host.indexOf(']');
    host = end > 0 ? host.substring(1, end) : host;
  } else {
    const colon: number = host.indexOf(':');
    if (colon >= 0) {
      host = host.substring(0, colon);
    }
  }
  return host === 'localhost' || host === '127.0.0.1' || host === '::1' || host === '0.0.0.0' ||
    host === '169.254.169.254' || host === 'metadata.google.internal' ||
    host.startsWith('127.') || host.startsWith('10.') || host.startsWith('192.168.') ||
    host.startsWith('169.254.') || host.startsWith('172.');
}

const DEFAULT_UA: string =
  'Mozilla/5.0 (Linux; Android 12; HarmonyOS) AppleWebKit/537.36 ' +
  '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

export class SyncHttp {
  private static curlProbed: boolean = false;
  private static curlOk: boolean = false;

  /** 系统有没有可用的 libcurl（决定 https 能不能走） */
  static isTlsAvailable(): boolean {
    if (!SyncHttp.curlProbed) {
      SyncHttp.curlProbed = true;
      try {
        // 先看自带 mbedTLS —— 设备上没有可 dlopen 的系统 TLS 库，
        // 真正让 https 能用的是编译进来的 mbedTLS（静态链接在 libentry.so 里）。
        const compiled: boolean = entry.tlsCompiledIn() === true;
        const viaCurl: boolean = entry.curlAvailable() === true;
        SyncHttp.curlOk = compiled || viaCurl;
      } catch (e) {
        SyncHttp.curlOk = false;
      }
    }
    return SyncHttp.curlOk;
  }

  /** 探测系统库，返回多行报告（真机上用来确认走哪条路） */
  static probe(): string {
    try {
      return `${entry.probeLibraries()}`;
    } catch (e) {
      const err = e as Error;
      return `[synchttp] 探测失败：${err.message}`;
    }
  }

  /**
   * 同步执行一次请求。
   *
   * 失败返回 ok=false + error，不抛异常 —— 调用方（java.ajax）要能区分
   * 「拿到空内容」和「请求失败」，否则书源会把错误串当正文吃进去。
   */
  static request(options: SyncHttpOptions): SyncHttpResult {
    const url: string = (options.url ?? '').trim();
    if (url.length === 0) {
      return SyncHttpResult.failure('[synchttp] url 为空');
    }
    // https 且没有 TLS 库时直接给出可执行的提示，不做无谓的 raw socket 尝试
    if (url.startsWith('https://') && !SyncHttp.isTlsAvailable()) {
      return SyncHttpResult.failure(
        '[synchttp] 当前设备无可用的 TLS 库，https 请求无法执行（java.ajax 需要 libcurl）');
    }
    const method: string = options.method ?? 'GET';
    const body: string = options.body ?? '';
    const ua: string = (options.userAgent ?? '').length > 0 ? (options.userAgent as string) : DEFAULT_UA;
    const cookie: string = options.cookie ?? '';
    // 隐私开关：去除 Referer / 禁止私网。java.ajax 走 native 直连，绕过 HttpClient，
    // 必须在这里就地处理，否则 SSRF 与溯源防护会被书源 @js 段绕开。
    const stripReferer: boolean = SettingsBridge.bool(KEY_STRIP_REFERER, false);
    const referer: string = stripReferer ? '' : (options.referer ?? '');
    let headers: string[] = options.headers ?? [];
    if (stripReferer && headers.length > 0) {
      headers = headers.filter((h: string): boolean => !h.toLowerCase().startsWith('referer:'));
    }
    if (SettingsBridge.bool(KEY_BLOCK_PRIVATE_NET, false) && isPrivateUrl(url)) {
      return SyncHttpResult.failure('[synchttp] 目标为私网/回环地址，已被拦截');
    }
    const timeoutMs: number = options.timeoutMs ?? 15000;
    const payload: SyncHttpPayload = {
      url: url,
      method: method,
      body: body,
      userAgent: ua,
      cookie: cookie,
      referer: referer,
      headers: headers,
      timeoutMs: timeoutMs
    };
    try {
      const raw: string = `${entry.syncRequest(payload)}`;
      // native 侧用 "[synchttp] " 前缀表示错误（与正常内容区分开）
      if (raw.startsWith('[synchttp] ')) {
        return SyncHttpResult.failure(raw);
      }
      return SyncHttpResult.success(raw);
    } catch (e) {
      const err = e as Error;
      return SyncHttpResult.failure(`[synchttp] 调用失败：${err.message}`);
    }
  }

  /**
   * 同步取原始字节。
   *
   * 走 native 的 syncRequestBase64：响应体在 C++ 侧按字节做 base64，过 UTF-8
   * 边界不变形（syncRequest 的文本通道会把 0x80 以上字节替换成 U+FFFD，
   * 字体/图片这类二进制拿到就是坏的）。
   *
   * @returns 成功返回字节；失败、被拦截、或 native 未提供该接口时返回 null
   */
  static requestBytes(options: SyncHttpOptions): Uint8Array | null {
    const url: string = (options.url ?? '').trim();
    if (url.length === 0) {
      return null;
    }
    if (url.startsWith('https://') && !SyncHttp.isTlsAvailable()) {
      return null;
    }
    if (SettingsBridge.bool(KEY_BLOCK_PRIVATE_NET, false) && isPrivateUrl(url)) {
      return null;
    }
    const stripReferer: boolean = SettingsBridge.bool(KEY_STRIP_REFERER, false);
    let headers: string[] = options.headers ?? [];
    if (stripReferer && headers.length > 0) {
      headers = headers.filter((h: string): boolean => !h.toLowerCase().startsWith('referer:'));
    }
    const payload: SyncHttpPayload = {
      url: url,
      method: options.method ?? 'GET',
      body: options.body ?? '',
      userAgent: (options.userAgent ?? '').length > 0 ? (options.userAgent as string) : DEFAULT_UA,
      cookie: options.cookie ?? '',
      referer: stripReferer ? '' : (options.referer ?? ''),
      headers: headers,
      timeoutMs: options.timeoutMs ?? 15000
    };
    try {
      // native 未提供该接口时（例如旧的 .so 还热着）静默降级成"取不到"，
      // 不要抛 —— 字体反爬本来就允许失败（返回 null 后书源会跳过去）
      const bytesFn: ESObject = (entry as ESObject).syncRequestBase64;
      if (typeof bytesFn !== 'function') {
        return null;
      }
      const raw: string = `${(entry as ESObject).syncRequestBase64(payload)}`;
      if (raw.length === 0 || raw.startsWith('[synchttp] ')) {
        return null;
      }
      return Codec.base64DecodeBytes(raw);
    } catch (e) {
      return null;
    }
  }

  /** java.ajax / java.connect 的 GET 简写 */
  static get(url: string, headers?: string[]): SyncHttpResult {
    const opt: SyncHttpOptions = { url: url, method: 'GET', headers: headers ?? [] };
    return SyncHttp.request(opt);
  }

  /** java.post 简写 */
  static post(url: string, body: string, headers?: string[]): SyncHttpResult {
    const opt: SyncHttpOptions = { url: url, method: 'POST', body: body, headers: headers ?? [] };
    return SyncHttp.request(opt);
  }
}
