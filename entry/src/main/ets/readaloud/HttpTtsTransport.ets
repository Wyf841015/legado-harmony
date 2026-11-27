/**
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/help/http/OkHttpUtils.kt（响应体 bytes / string 双通路）
 *   · app/src/main/java/io/legado/app/models/AudioTTS.kt（合成结果落成音频文件前的字节形态）
 *
 * 为什么是**两个** transport：
 *   · `BinaryTtsTransport` 走 @kit.NetworkKit 的 `http.createHttp()` + `ARRAY_BUFFER`，
 *     专供「响应体就是音频」的源（httpTTS 的主流形态）。这里**不能**用 net/HttpClient：
 *     那个封装把响应统一按字符集解码成 string（见 HttpClient.decodeResponse），
 *     MP3/PCM 字节当文本解码一次就废了 —— 这不是谨慎，是实测会坏。
 *   · `TextTtsTransport` 走 net/HttpClient，专供「响应是 JSON、音频在 base64 字段里」的源。
 *     这类响应本来就是文本，用 HttpClient 才能白拿它已有的 cookie jar / 重试 / 两级限流。
 *
 * 组装入口 `createTtsTransport(format)`：
 *   AUTO/RAW → BinaryTtsTransport，BASE64_JSON → TextTtsTransport。
 *
 * 本文件是唯一 import @kit 的朗读文件（传输层）。业务逻辑（模板/解码/状态机/切句）
 * 都不依赖它，因此可以在 Node 里用假 transport 跑断言。
 */

import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { HttpClient, HttpRequest, RequestMethod, StrResponse } from '../net/HttpClient';
import {
  TtsHttpRequest,
  TtsHttpResponse,
  TtsResponseFormat,
  TtsTransport,
  TtsTemplate,
} from './TtsEngine';

/** 合成请求的连接超时：TTS 首包通常很快，连不上就该尽快失败并换段重试 */
export const TTS_CONNECT_TIMEOUT_MS: number = 8000;

/** 合成请求的读超时：长句合成（含云端）可能几秒，给足 */
export const TTS_READ_TIMEOUT_MS: number = 30000;

/** Map → Record（http 模块的 header 只认 Record） */
function headerToRecord(headers: Map<string, string>): Record<string, string> {
  const record: Record<string, string> = {};
  headers.forEach((value: string, key: string) => {
    record[key] = value;
  });
  return record;
}

/** http 的响应 header → Map（同名多值取最后一个非空） */
function responseHeaderToMap(header: Object): Map<string, string> {
  const out: Map<string, string> = new Map<string, string>();
  if (header === null || header === undefined) {
    return out;
  }
  const record: Record<string, string> = header as Record<string, string>;
  const keys: string[] = Object.keys(record);
  for (let i: number = 0; i < keys.length; i++) {
    const key: string = keys[i];
    const value: string = record[key];
    if (key !== undefined && key.length > 0) {
      out.set(key.toLowerCase(), value === undefined || value === null ? '' : `${value}`);
    }
  }
  return out;
}

/** 请求方法字符串 → http.RequestMethod（未知一律 GET） */
function toHttpMethod(method: string): http.RequestMethod {
  const upper: string = method.trim().toUpperCase();
  if (upper === 'POST') {
    return http.RequestMethod.POST;
  }
  if (upper === 'PUT') {
    return http.RequestMethod.PUT;
  }
  if (upper === 'DELETE') {
    return http.RequestMethod.DELETE;
  }
  return http.RequestMethod.GET;
}

/** 请求方法字符串 → net/HttpClient 的枚举 */
function toClientMethod(method: string): RequestMethod {
  const upper: string = method.trim().toUpperCase();
  if (upper === 'POST') {
    return RequestMethod.POST;
  }
  if (upper === 'PUT') {
    return RequestMethod.PUT;
  }
  if (upper === 'DELETE') {
    return RequestMethod.DELETE;
  }
  return RequestMethod.GET;
}

/**
 * 二进制传输：响应体原样拿 ArrayBuffer。
 * 网络层失败不抛，而是把原因放进 `TtsHttpResponse.error`（让 TtsEngine 统一包装成
 * TtsEngineError，错误信息才有引擎名与状态码两段上下文）。
 */
export class BinaryTtsTransport implements TtsTransport {

  async send(request: TtsHttpRequest): Promise<TtsHttpResponse> {
    const out: TtsHttpResponse = new TtsHttpResponse();
    const client: http.HttpRequest = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: toHttpMethod(request.method),
        header: headerToRecord(request.headers),
        // 音频必须按字节取；STRING 会把 mp3 解码成乱码
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: TTS_CONNECT_TIMEOUT_MS,
        readTimeout: TTS_READ_TIMEOUT_MS,
        usingCache: false,
        priority: 1,
      };
      if (request.body.length > 0 && toHttpMethod(request.method) !== http.RequestMethod.GET) {
        options.extraData = request.body;
      }
      const raw: http.HttpResponse = await client.request(request.url, options);
      out.statusCode = raw.responseCode as number;
      out.ok = out.statusCode >= 200 && out.statusCode < 300;
      const headers: Map<string, string> = responseHeaderToMap(raw.header);
      out.contentType = headers.has('content-type') ? `${headers.get('content-type')}` : '';
      const result: string | Object | ArrayBuffer = raw.result;
      if (typeof result === 'string') {
        // 平台没按 ARRAY_BUFFER 返回（极少见）：至少把文本交出去，由解码层判定
        out.text = `${result}`;
        out.bytes = TtsTemplate.utf8Bytes(out.text);
      } else if (raw.resultType === http.HttpDataType.OBJECT) {
        out.text = JSON.stringify(result);
        out.bytes = TtsTemplate.utf8Bytes(out.text);
      } else {
        const buffer: ArrayBuffer = result as ArrayBuffer;
        out.bytes = new Uint8Array(buffer);
        // JSON 型响应的正文要能当文本读（TtsEngine 的 AUTO/BASE64_JSON 判定用得上）
        if (out.contentType.toLowerCase().indexOf('json') >= 0) {
          out.text = TtsTemplate.jsonishDecode(out.bytes);
        }
      }
      return out;
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      out.ok = false;
      out.statusCode = 0;
      out.error = `网络异常(${err.code}): ${err.message}`;
      return out;
    } finally {
      client.destroy();
    }
  }
}

/**
 * 文本传输：走 net/HttpClient（白拿 cookie jar / 重试 / 限流）。
 * 用于「音频藏在 JSON 的 base64 字段」的源 —— 这类响应本来就该按文本读。
 */
export class TextTtsTransport implements TtsTransport {

  constructor(useCookie: boolean = true, retry: number = 1) {
    this.useCookie = useCookie;
    this.retry = retry;
  }

  private useCookie: boolean;
  private retry: number;

  async send(request: TtsHttpRequest): Promise<TtsHttpResponse> {
    const out: TtsHttpResponse = new TtsHttpResponse();
    const req: HttpRequest = new HttpRequest(request.url)
      .setMethod(toClientMethod(request.method))
      .setUseCookie(this.useCookie)
      .setRetry(this.retry)
      .setTimeout(TTS_CONNECT_TIMEOUT_MS, TTS_READ_TIMEOUT_MS);
    request.headers.forEach((value: string, key: string) => {
      req.header(key, value);
    });
    if (request.body.length > 0 && toClientMethod(request.method) !== RequestMethod.GET) {
      req.setBody(request.body);
    }
    const resp: StrResponse = await HttpClient.request(req);
    out.statusCode = resp.code;
    out.ok = resp.ok;
    out.text = resp.body;
    out.error = resp.error;
    out.contentType = HttpClient.headerOf(resp.headers, 'content-type');
    out.bytes = TtsTemplate.utf8Bytes(resp.body);
    return out;
  }
}

/**
 * 按响应格式选传输实现。
 * 调用方（装配层）只需要知道自己配的源回什么格式；两者的接口完全一致，
 * 所以引擎代码一行都不用改。
 */
export function createTtsTransport(format: TtsResponseFormat): TtsTransport {
  if (format === TtsResponseFormat.BASE64_JSON) {
    return new TextTtsTransport();
  }
  return new BinaryTtsTransport();
}
